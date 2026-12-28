terraform {
  # Validation rules that refer to other variables need 1.9
  required_version = ">= 1.9.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.2.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# RustFS's access and secret keys, kept in Vault and synced by External Secrets Operator, so they aren't in Terraform
# state. (The Secret is named differently to the one Terraform used to make, as ESO won't take over an existing Secret.)
module "credentials" {
  source = "../generated-secret"

  keys = {
    RUSTFS_ACCESS_KEY = 32
    RUSTFS_SECRET_KEY = 64
  }
  vault_secret_name        = "object-store/${var.namespace}/${var.name}"
  k8s_secret_name          = "${var.name}-object-store-keys"
  k8s_namespace            = var.namespace
  k8s_service_account_name = "${var.namespace}-${var.name}-object-store"
  vault_role_name          = "${var.namespace}-${var.name}-object-store"

  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
}

# Only made here when the volume needs backing up: the chart can only label its own volume through commonLabels, which
# would also change the pods' selector labels
resource "kubernetes_persistent_volume_claim_v1" "data" {
  count = var.longhorn_recurring_job_name != null ? 1 : 0

  metadata {
    name      = "${var.name}-object-store-data"
    namespace = var.namespace
    labels = {
      "recurring-job.longhorn.io/source"                             = "enabled"
      "recurring-job.longhorn.io/${var.longhorn_recurring_job_name}" = "enabled"
    }
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = "longhorn"
    resources {
      requests = {
        storage = var.storage_size
      }
    }
  }

  wait_until_bound = false
}

# Restores the volume's newest backup into a scratch one every month, to check that it works
module "restore_test" {
  source = "../volume-restore-test"
  count  = var.restore_test != null ? 1 : 0

  name            = kubernetes_persistent_volume_claim_v1.data[0].metadata[0].name
  claim_namespace = var.namespace
  claim_name      = kubernetes_persistent_volume_claim_v1.data[0].metadata[0].name
  schedule        = var.restore_test.schedule
  zone            = var.restore_test.zone
  tolerations     = var.restore_test.tolerations
}

resource "helm_release" "this" {
  name             = "${var.name}-rustfs"
  namespace        = var.namespace
  repository       = "https://charts.rustfs.com"
  chart            = "rustfs"
  version          = "1.1.0"
  atomic           = true
  create_namespace = false
  wait             = true
  max_history      = 10

  # The pod label and affinity are only added when they're set, so other stores' values don't change
  values = concat([
    yamlencode({
      mode = {
        standalone = merge(
          { enabled = true },
          var.longhorn_recurring_job_name != null ? {
            existingClaim = { dataClaim = kubernetes_persistent_volume_claim_v1.data[0].metadata[0].name }
          } : {}
        )
        distributed = {
          enabled = false
        }
      }

      storageclass = {
        name            = "longhorn"
        dataStorageSize = var.storage_size
      }

      ingress = {
        enabled = false
      }

      resources = { requests = { cpu = var.cpu_request, memory = var.memory_request } }

      # Without this, the kubelet changes the owner of every file on the volume each time RustFS starts, which took
      # about an hour for Loki's 50Gi. This only does it when the volume's top folder is wrong.
      podSecurityContext = {
        fsGroupChangePolicy = "OnRootMismatch"
      }

      secret = {
        existingSecret = module.credentials.k8s_secret_name
      }

      config = {
        rustfs = {
          log_level = "warn"

          # Logs go to stdout for Alloy to collect, rather than to a file on a separate volume
          obs_log_directory = ""

          # Only metrics go over OTLP, as Prometheus's OTLP receiver doesn't accept traces or logs. use_stdout would
          # also print every span and metrics export to stdout, which made Loki's store the biggest source of logs.
          obs_endpoint = {
            enabled       = true
            base_endpoint = "http://kube-prometheus-kube-prome-prometheus.monitoring.svc.cluster.local:9090/api/v1/otlp"
            use_stdout    = false
            metrics       = { enabled = true }
            trace         = { enabled = false }
            logs          = { enabled = false }
          }
        }
      }

      extraEnv = [
        # RustFS only logs to stdout by default outside production, and this shouldn't depend on obs_environment
        { name = "RUSTFS_OBS_LOG_STDOUT_ENABLED", value = "true" },
        # labels for the metrics RustFS sends Prometheus. RustFS sets service.name itself, from RUSTFS_OBS_SERVICE_NAME
        # (default "RustFS"), which overrides OTEL_SERVICE_NAME.
        { name = "RUSTFS_OBS_SERVICE_NAME", value = "${var.name}-rustfs" },
        { name = "K8S_POD_NAME", valueFrom = { fieldRef = { fieldPath = "metadata.name" } } },
        {
          name  = "OTEL_RESOURCE_ATTRIBUTES"
          value = "service.namespace=${var.namespace},service.instance.id=$(K8S_POD_NAME),k8s.namespace.name=${var.namespace},k8s.pod.name=$(K8S_POD_NAME)"
        },
        # The scanner paces its disk reads from the block device's rotational flag: 100 operations/s on spinning or
        # unknown media, 4000 on flash. Longhorn's v1 iSCSI devices always report themselves as rotational
        # (https://github.com/longhorn/longhorn/issues/14481), though every Longhorn disk here is NVMe, so the scanner
        # held itself to 100 and never got through Loki's store in its 30-minute limit (#294). These are RustFS's flash
        # defaults. Remove them once Longhorn reports the flag from the replicas' disks.
        { name = "RUSTFS_SCANNER_DISK_IO_BUDGET_IOPS", value = "4000" },
        { name = "RUSTFS_SCANNER_DISK_IO_BUDGET_BYTES_PER_SEC", value = tostring(256 * 1024 * 1024) },
        # With its idle sleeps on, the scanner spent about 87% of each cycle asleep and never got through Loki's store
        # in its 30-minute limit (#294). The I/O budget above, and RustFS putting foreground requests first, still
        # keep it out of the way.
        { name = "RUSTFS_SCANNER_IDLE_MODE", value = "false" },
      ]
    })],
    var.part_of == null ? [] : [yamlencode({ podLabels = { "app.kubernetes.io/part-of" = var.part_of } })],
    # With a node affinity, the chart also adds a hard anti-affinity against every RustFS pod in the namespace, which
    # would keep two stores pinned to the same node apart. There's only one pod, so it's turned off.
    length(var.required_node_labels) == 0 ? [] : [yamlencode({
      affinity = {
        nodeAffinity = {
          requiredDuringSchedulingIgnoredDuringExecution = {
            nodeSelectorTerms = [{
              matchExpressions = [for key, value in var.required_node_labels : { key = key, operator = "In", values = [value] }]
            }]
          }
        }
        podAntiAffinity = { enabled = false }
      }
    })]
  )
}

resource "kubernetes_job_v1" "bucket" {
  for_each = var.buckets

  metadata {
    name      = "create-${var.name}-bucket-${each.key}"
    namespace = var.namespace
  }

  spec {
    backoff_limit = 6

    template {
      metadata {}

      spec {
        restart_policy = "OnFailure"

        container {
          name    = "create-bucket"
          image   = "rustfs/rc:${local.rc_image_tag}"
          command = ["/bin/sh", "-c"]
          args    = [local.bucket_scripts[each.key]]

          env {
            name = "RUSTFS_ACCESS_KEY"
            value_from {
              secret_key_ref {
                name = module.credentials.k8s_secret_name
                key  = "RUSTFS_ACCESS_KEY"
              }
            }
          }

          env {
            name = "RUSTFS_SECRET_KEY"
            value_from {
              secret_key_ref {
                name = module.credentials.k8s_secret_name
                key  = "RUSTFS_SECRET_KEY"
              }
            }
          }
        }
      }
    }
  }

  wait_for_completion = true
  timeouts {
    create = "10m"
  }

  depends_on = [helm_release.this]
}

# The S3 API on a public hostname, for apps whose users upload and download directly with presigned URLs (such as
# Outline). Only the public buckets' paths are routed: the same port also serves RustFS's admin API under /rustfs/, and
# the console (port 9001) is never exposed. Uses path-style URLs, https://<host>/<bucket>/<key>
resource "kubernetes_ingress_v1" "public_api" {
  count = var.public_api != null ? 1 : 0

  metadata {
    name      = "${var.name}-object-store"
    namespace = var.namespace
    annotations = {
      "cert-manager.io/cluster-issuer"                   = var.public_api.cluster_issuer
      "traefik.ingress.kubernetes.io/router.middlewares" = "kube-system-redirect-https@kubernetescrd"
    }
  }

  spec {
    tls {
      hosts       = [var.public_api.host]
      secret_name = "${var.name}-object-store-tls"
    }

    rule {
      host = var.public_api.host
      http {
        dynamic "path" {
          for_each = var.public_api.buckets
          content {
            path      = "/${path.value}"
            path_type = "Prefix"
            backend {
              service {
                name = "${var.name}-rustfs-svc"
                port {
                  number = 9000
                }
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_job_v1.bucket]
}

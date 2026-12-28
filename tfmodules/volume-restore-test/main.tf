terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

locals {
  # renovate: datasource=docker depName=python
  python_image_tag = "3.15.3-alpine3.25@sha256:13776e2caf0d34b5e76aedb7cec8682d4912b694e2cfda15ec7391124c1d211b"

  # VolumeRestoreTestOverdue (in the kube-prometheus-stack module) refers to this namespace by name
  namespace = "volume-restore-test"

  # The only volume, PV, claim and pod the test can delete
  scratch_name = "restore-test-vault"

  # The names Vault's chart gives them
  vault_claim        = "data-vault-0"
  vault_stateful_set = "vault"

  # Runs on the restored volume, which restore.py adds, along with its name, owner and image
  check_pod = {
    apiVersion = "v1"
    kind       = "Pod"
    metadata   = { labels = { "app.kubernetes.io/name" = "volume-restore-check" } }
    spec = {
      restartPolicy                = "Never"
      automountServiceAccountToken = false
      enableServiceLinks           = false
      nodeSelector                 = var.zone == null ? {} : { "topology.kubernetes.io/zone" = var.zone }
      tolerations                  = var.tolerations
      # The same user as Vault's own pod, as only it can read the files
      securityContext = {
        runAsNonRoot   = true
        runAsUser      = 100
        runAsGroup     = 1000
        fsGroup        = 1000
        seccompProfile = { type = "RuntimeDefault" }
      }
      containers = [{
        name      = "check"
        command   = ["sh", "/scripts/check-vault.sh"]
        resources = { requests = { cpu = "10m", memory = "128Mi" } }
        securityContext = {
          allowPrivilegeEscalation = false
          readOnlyRootFilesystem   = true
          capabilities             = { drop = ["ALL"] }
        }
        volumeMounts = [
          { name = "restored", mountPath = "/restored" },
          { name = "scripts", mountPath = "/scripts", readOnly = true },
          { name = "tmp", mountPath = "/tmp" },
        ]
      }]
      volumes = [
        { name = "scripts", configMap = { name = kubernetes_config_map_v1.vault.metadata[0].name } },
        { name = "tmp", emptyDir = {} },
      ]
    }
  }
}

resource "kubernetes_namespace_v1" "volume_restore_test" {
  metadata {
    name = local.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
    }
  }
}

# The restored data is real, so nothing can reach the pod that has it, and it can't reach anything
resource "kubernetes_network_policy_v1" "restored_data" {
  metadata {
    name      = "restored-data"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = local.check_pod.metadata.labels
    }
    policy_types = ["Ingress", "Egress"]
  }
}

resource "kubernetes_config_map_v1" "vault" {
  metadata {
    name      = "vault"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }

  data = {
    "restore.py"     = file("${path.module}/files/restore.py")
    "check-vault.sh" = file("${path.module}/files/check-vault.sh")
  }
}

# Separate from the scripts, as it refers to them by name
resource "kubernetes_config_map_v1" "vault_check_pod" {
  metadata {
    name      = "vault-check-pod"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }

  data = {
    "pod.json" = jsonencode(local.check_pod)
  }
}

# VolumeRestoreTestOverdue fires if this hasn't succeeded in 8 days
resource "kubernetes_cron_job_v1" "vault" {
  metadata {
    name      = "vault"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }

  spec {
    schedule                      = var.vault_schedule
    timezone                      = "Etc/UTC"
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 1
    failed_jobs_history_limit     = 1

    job_template {
      metadata {}
      spec {
        # The WireGuard tunnel dropping breaks a restore
        backoff_limit = 3
        # Covers every attempt. Without it, one that hung would block the next week's test
        active_deadline_seconds = 14400
        # The restored claim belongs to the Job, so this also deletes one that a crashed test left
        ttl_seconds_after_finished = 86400

        template {
          metadata {
            labels = { "app.kubernetes.io/name" = "volume-restore-test" }
          }
          spec {
            service_account_name = kubernetes_service_account_v1.restore.metadata[0].name
            restart_policy       = "Never"
            node_selector        = local.check_pod.spec.nodeSelector
            # Time to clean up if it's stopped
            termination_grace_period_seconds = 120

            dynamic "toleration" {
              for_each = var.tolerations
              content {
                key      = toleration.value.key
                operator = toleration.value.operator
                value    = toleration.value.value
                effect   = toleration.value.effect
              }
            }

            security_context {
              run_as_non_root = true
              run_as_user     = 65534
              run_as_group    = 65534
              seccomp_profile {
                type = "RuntimeDefault"
              }
            }

            container {
              name    = "restore"
              image   = "python:${local.python_image_tag}"
              command = ["python", "/scripts/restore.py"]

              env {
                name  = "CLAIM"
                value = "${var.vault_namespace}/${local.vault_claim}"
              }
              env {
                name  = "STATEFUL_SET"
                value = "${var.vault_namespace}/${local.vault_stateful_set}"
              }
              env {
                name  = "SCRATCH_NAME"
                value = local.scratch_name
              }
              env {
                name  = "LONGHORN_NAMESPACE"
                value = var.longhorn_namespace
              }
              env {
                name  = "STORAGE_CLASS"
                value = var.storage_class
              }
              dynamic "env" {
                for_each = var.zone[*]
                content {
                  name  = "ZONE"
                  value = env.value
                }
              }
              env {
                name = "NAMESPACE"
                value_from {
                  field_ref {
                    field_path = "metadata.namespace"
                  }
                }
              }
              env {
                name = "JOB_NAME"
                value_from {
                  field_ref {
                    field_path = "metadata.labels['batch.kubernetes.io/job-name']"
                  }
                }
              }
              env {
                name = "JOB_UID"
                value_from {
                  field_ref {
                    field_path = "metadata.labels['batch.kubernetes.io/controller-uid']"
                  }
                }
              }

              resources {
                requests = { cpu = "10m", memory = "32Mi" }
              }

              security_context {
                # The provider sets this to false if it's left out, whatever the pod's says
                run_as_non_root            = true
                allow_privilege_escalation = false
                read_only_root_filesystem  = true
                capabilities {
                  drop = ["ALL"]
                }
              }

              volume_mount {
                name       = "scripts"
                mount_path = "/scripts"
                read_only  = true
              }
              volume_mount {
                name       = "config"
                mount_path = "/config"
                read_only  = true
              }
            }

            volume {
              name = "scripts"
              config_map {
                name = kubernetes_config_map_v1.vault.metadata[0].name
              }
            }
            volume {
              name = "config"
              config_map {
                name = kubernetes_config_map_v1.vault_check_pod.metadata[0].name
              }
            }
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_role_binding_v1.scratch,
    kubernetes_role_binding_v1.longhorn,
    kubernetes_role_binding_v1.vault,
    kubernetes_cluster_role_binding_v1.persistent_volumes,
    kubernetes_network_policy_v1.restored_data,
  ]
}

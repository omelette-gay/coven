terraform {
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

module "namespace" {
  source = "../namespace"

  name                 = "glitchtip"
  allowed_hostnames    = [var.host]
  default_deny_ingress = false
}

# GlitchTip's Django SECRET_KEY, kept in Vault and synced by External Secrets Operator, so it isn't in Terraform state.
# It only signs sessions, cookies and password-reset tokens (SSO is the only way in, so there's no MFA to break), so
# increasing `revision` to rotate it just logs everyone out. The Secret is named differently to the one Terraform used to
# make, as ESO won't take over an existing Secret.
module "secret_key" {
  source = "../generated-secret"

  keys                     = { SECRET_KEY = 64 }
  vault_secret_name        = "glitchtip/secret-key"
  k8s_secret_name          = "glitchtip-secret-key"
  k8s_namespace            = module.namespace.name
  k8s_service_account_name = "glitchtip-secret-key"
  vault_role_name          = "glitchtip-secret-key"

  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
}

module "keycloak_client" {
  source = "../keycloak-client"

  keycloak_url        = var.keycloak_url
  secret_revision     = var.keycloak_secret_revision
  keycloak_realm      = var.keycloak_realm
  client_id           = "glitchtip"
  client_name         = "GlitchTip"
  valid_redirect_uris = ["https://${var.host}/accounts/oidc/keycloak/login/callback/"]
  k8s_namespace       = module.namespace.name
  k8s_secret_name     = "glitchtip-oidc"
}

module "object_store" {
  source = "../object-store"

  name      = "glitchtip"
  namespace = module.namespace.name
  part_of   = module.namespace.name
  buckets   = ["glitchtip"]

  memory_request = "112Mi"

  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
}

locals {
  # Created by cert-manager for the Ingress, and also used by the router that blocks the metrics path
  tls_secret_name = "glitchtip-tls"
}

# Hides GlitchTip's metrics from the web. Prometheus scrapes them inside the cluster.
module "block_metrics_path" {
  source = "../traefik-block-path"

  namespace       = module.namespace.name
  host            = var.host
  path_regexp     = "^/metrics"
  tls_secret_name = local.tls_secret_name
}

locals {
  # Created by the CNPG cluster chart (release `db`), with the app user's credentials and connection details
  db_secret_name = "db-cluster-app"

  # GlitchTip's PostgreSQL major version. Changing it upgrades the database in place, with downtime: read "Major
  # upgrades" in docs/backups-and-recovery.md first
  postgresql_major = "18"
}

module "backup_gcp_credentials" {
  source = "../backup-credentials"
  count  = var.backup_bucket != null ? 1 : 0

  backup_bucket                 = var.backup_bucket
  service_name                  = "glitchtip"
  object_prefix                 = "cnpg/glitchtip/"
  credential_type               = "sa-key"
  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
  k8s_namespace                 = module.namespace.name
  k8s_secret_name               = "glitchtip-gcp-backup-creds"
  test_restore                  = true
}

# GlitchTip's database. It's made with the CNPG cluster chart rather than the GlitchTip chart's own `postgresql`, which
# can't set an image (so it couldn't use the shared catalog, see ADR 009) and ignores monitoring.
# It was created by importing the database from the GlitchTip chart's old cluster, `glitchtip-pg` (#128).
module "db" {
  source = "../postgres-cluster"

  namespace        = module.namespace.name
  database         = "glitchtip"
  owner            = "glitchtip"
  postgresql_major = local.postgresql_major
  instances        = var.postgresql_instances
  preferred_zone   = var.postgresql_preferred_zone
  tolerations      = var.postgresql_tolerations
  memory_request   = "208Mi"
  storage_size     = var.postgresql_storage_size

  # with no backup bucket (the testlab), the database isn't backed up
  backup_bucket             = var.backup_bucket
  backup_credentials_secret = one(module.backup_gcp_credentials[*].k8s_secret_name)
  # Staggered from Keycloak (08:30 and 20:30) and Vikunja (09:00 and 21:00)
  backup_schedule                 = "0 30 9,21 * * *"
  backup_sidecar_memory_request   = "80Mi"
  restore_test_credentials_secret = one(module.backup_gcp_credentials[*].restore_test_secret_name)
  restore_test_schedule           = "0 1 * * 4"
  restore_test_zone               = var.restore_test_zone
}

# Backs up RustFS's volume (uploaded files such as source maps) with a Longhorn recurring job. The RustFS chart made the
# volume, so it's labelled here rather than by the object-store module, which would switch to a new, empty volume.
# Longhorn copies a PVC's recurring job labels to its volume when it has the `source` label
resource "kubernetes_labels" "object_store_backup" {
  count = var.longhorn_recurring_job_name != null ? 1 : 0

  api_version = "v1"
  kind        = "PersistentVolumeClaim"
  metadata {
    name      = "glitchtip-rustfs-data"
    namespace = module.namespace.name
  }
  labels = {
    "recurring-job.longhorn.io/${var.longhorn_recurring_job_name}" = "enabled"
    "recurring-job.longhorn.io/source"                             = "enabled"
  }

  depends_on = [module.object_store]
}

module "object_store_restore_test" {
  source = "../volume-restore-test"
  count  = var.longhorn_recurring_job_name != null ? 1 : 0

  claim_namespace = kubernetes_labels.object_store_backup[0].metadata[0].namespace
  claim_name      = kubernetes_labels.object_store_backup[0].metadata[0].name
  schedule        = "0 5 9 * *"
  zone            = var.restore_test_zone
}

resource "helm_release" "this" {
  name          = "glitchtip"
  namespace     = module.namespace.name
  repository    = "https://gitlab.com/api/v4/projects/16325141/packages/helm/stable"
  chart         = "glitchtip"
  version       = "9.2.0"
  atomic        = true
  timeout       = 900
  wait          = true
  wait_for_jobs = true
  max_history   = 10

  values = [
    yamlencode({
      # The web pod used up to 469Mi against the chart's 512Mi limit. Keep a memory limit, as GlitchTip sizes its
      # symbolication cache from it, but drop the CPU limit (see docs/resource-requests.md)
      resources = {
        requests = { cpu = "10m", memory = "544Mi" }
        limits   = { cpu = null, memory = "1Gi" }
      }

      glitchtip = {
        existingSecret = module.secret_key.k8s_secret_name
        domain         = "https://${var.host}"
        database = {
          existingSecret    = local.db_secret_name
          existingSecretKey = "uri"
        }
      }

      extraEnvVars = [
        {
          name  = "ENABLE_USER_REGISTRATION"
          value = "false"
        },
        {
          name  = "ENABLE_SOCIAL_APPS_USER_REGISTRATION"
          value = "true"
        },
        {
          name  = "GLITCHTIP_ENABLE_LOGS"
          value = "false"
        },
        {
          name  = "GLITCHTIP_ENABLE_UPTIME"
          value = "false"
        },
        {
          name  = "ENABLE_OBSERVABILITY_API"
          value = "true"
        },
        {
          name  = "GLITCHTIP_ENABLE_DUCKDB"
          value = "true"
        },
        {
          name  = "DEFAULT_FILE_STORAGE"
          value = "storages.backends.s3boto3.S3Boto3Storage"
        },
        {
          name  = "AWS_STORAGE_BUCKET_NAME"
          value = "glitchtip"
        },
        {
          name  = "AWS_S3_ENDPOINT_URL"
          value = module.object_store.endpoint
        },
        {
          name  = "AWS_S3_ADDRESSING_STYLE"
          value = "path"
        },
        {
          name = "AWS_ACCESS_KEY_ID"
          valueFrom = {
            secretKeyRef = {
              name = module.object_store.credentials_secret_name
              key  = "RUSTFS_ACCESS_KEY"
            }
          }
        },
        {
          name = "AWS_SECRET_ACCESS_KEY"
          valueFrom = {
            secretKeyRef = {
              name = module.object_store.credentials_secret_name
              key  = "RUSTFS_SECRET_KEY"
            }
          }
        },
        {
          name  = "EMAIL_URL",
          value = "smtp://${var.smtp_host}:${var.smtp_port}"
        },
        {
          name  = "DEFAULT_FROM_EMAIL",
          value = var.sender_email
        }
      ]

      ingress = {
        enabled = true
        annotations = {
          "cert-manager.io/cluster-issuer" = var.cluster_issuer
        }
        hosts = [{
          host = var.host
          paths = [{
            path     = "/"
            pathType = "Prefix"
          }]
        }]
        tls = [{
          hosts      = [var.host]
          secretName = local.tls_secret_name
        }]
      }

      monitoring = {
        enabled = true
      }

      # The chart's default requests are well above what Valkey uses; its default limits stay. The chart can only label
      # Valkey's pods, not GlitchTip's own
      valkey = {
        podLabels = { "app.kubernetes.io/part-of" = module.namespace.name }
        resources = { requests = { cpu = "10m", memory = "32Mi" } }
        networkPolicy = {
          ingress = [
            {
              from  = [{ podSelector = { matchLabels = { "app.kubernetes.io/name" = "glitchtip" } } }]
              ports = [{ port = 6379, protocol = "TCP" }]
            },
            {
              from = [{
                namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = "monitoring" } }
                podSelector       = { matchLabels = { "app.kubernetes.io/name" = "prometheus" } }
              }]
              ports = [{ port = 9121, protocol = "TCP" }]
            },
          ]
        }
        metrics = {
          enabled  = true
          exporter = { resources = { requests = { cpu = "10m", memory = "48Mi" } } }
          serviceMonitor = {
            enabled = true
          }
        }
      }

      # The database is the `db` release above
      postgresql = {
        enabled = false
      }

      # GlitchTip doesn't tolerate grimhilde's taint, so every replica runs on strix, and a second one wouldn't survive
      # strix going down. With one, the chart doesn't make a PodDisruptionBudget, and a rollout still starts the new pod
      # first
      replicaCount = 1

    })
  ]

  depends_on = [module.object_store, module.block_metrics_path, module.db]
}

# The Job below copies the Keycloak client secret into GlitchTip's database, and a Job only runs once, so it has to be
# replaced to run again after the secret is rotated. This changes when keycloak_secret_revision does, which is also
# what rotates the secret. It's created with the revision, so adding it doesn't re-run the Job.
resource "terraform_data" "oidc_secret_revision" {
  input = var.keycloak_secret_revision
}

resource "kubernetes_job_v1" "configure_oidc" {
  metadata {
    name      = "glitchtip-configure-oidc"
    namespace = module.namespace.name
  }

  spec {
    backoff_limit = 6

    template {
      metadata {}

      spec {
        restart_policy = "OnFailure"

        container {
          name = "configure-oidc"
          # The same GlitchTip version as the chart deploys (its appVersion), so the Job never runs a different version to the
          # database it writes to. It's known after apply when the chart is upgraded, which replaces the Job to run it again
          image   = "glitchtip/glitchtip:${helm_release.this.metadata.app_version}"
          command = ["python", "manage.py", "shell", "-c"]
          args = [<<-PYTHON
            import os
            from allauth.socialaccount.models import SocialApp

            app, _ = SocialApp.objects.update_or_create(
                provider="openid_connect",
                provider_id="keycloak",
                defaults={
                    "name": "Keycloak",
                    "client_id": os.environ["KEYCLOAK_CLIENT_ID"],
                    "secret": os.environ["KEYCLOAK_CLIENT_SECRET"],
                    "settings": {
                        "server_url": os.environ["KEYCLOAK_SERVER_URL"]
                        + "/realms/"
                        + os.environ["KEYCLOAK_REALM"]
                        + "/.well-known/openid-configuration"
                    },
                },
            )
          PYTHON
          ]

          env {
            name = "DATABASE_URL"
            value_from {
              secret_key_ref {
                name = local.db_secret_name
                key  = "uri"
              }
            }
          }

          env {
            name = "KEYCLOAK_CLIENT_ID"
            value_from {
              secret_key_ref {
                name = module.keycloak_client.k8s_secret_name
                key  = "client_id"
              }
            }
          }

          env {
            name = "KEYCLOAK_CLIENT_SECRET"
            value_from {
              secret_key_ref {
                name = module.keycloak_client.k8s_secret_name
                key  = "client_secret"
              }
            }
          }

          env {
            name  = "KEYCLOAK_SERVER_URL"
            value = var.keycloak_url
          }

          env {
            name  = "KEYCLOAK_REALM"
            value = var.keycloak_realm
          }
        }
      }
    }
  }

  lifecycle {
    replace_triggered_by = [terraform_data.oidc_secret_revision]
  }

  depends_on = [helm_release.this, module.keycloak_client]
}

resource "kubernetes_manifest" "probe" {
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "Probe"
    metadata = {
      name      = "glitchtip-https"
      namespace = module.namespace.name
    }
    spec = {
      interval = "60s"
      module   = "http_2xx"
      prober   = var.blackbox_prober
      targets = {
        staticConfig = {
          static = ["https://${var.host}/"]
          labels = { part_of = module.namespace.name }
        }
      }
    }
  }

  depends_on = [helm_release.this]
}

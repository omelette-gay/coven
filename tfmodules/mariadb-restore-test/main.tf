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
  python_image     = "python:${local.python_image_tag}"

  # Only for its client programs. The restored database uses the live one's image
  # renovate: datasource=docker depName=mariadb
  mariadb_image_tag = "12.3.4@sha256:b34e1f2b9d369e43e98f3345357ad009bbbe05ccba97c83f1ee616b6f614d021"

  # Made by the mariadb-operator module, along with what the tests share
  namespace            = "mariadb-restore-test"
  service_account_name = "mariadb-restore-test"

  scratch_name = "restore-test-${var.name}"

  # The backups are nightly. The same as MariaDBBackupStale's limit
  max_backup_age_hours = 26

  node_selector = var.zone == null ? {} : { "topology.kubernetes.io/zone" = var.zone }

  # So that it can run in a zone whose node is tainted (ADR 013)
  tolerations = var.zone == null ? [] : [{ key = "coven.omelette.gay/location", operator = "Exists", effect = "NoSchedule" }]

  # The restored database. restore.py adds its name, owner, image, volume size and root password.
  # It has no metrics, so it can't set off the MySQL alerts, and no backups of its own
  mariadb = {
    apiVersion = "k8s.mariadb.com/v1alpha1"
    kind       = "MariaDB"
    spec = {
      replicas = 1
      storage = {
        # Deletes the volume with the database
        pvcRetentionPolicy = { whenDeleted = "Delete", whenScaled = "Delete" }
      }
      bootstrapFrom = {
        backupContentType = "Physical"
        s3 = {
          bucket                      = var.backup_bucket
          prefix                      = var.backup_prefix
          endpoint                    = "storage.googleapis.com"
          region                      = "europe-west2"
          tls                         = { enabled = true }
          accessKeyIdSecretKeyRef     = { name = var.credentials_secret, key = "AWS_ACCESS_KEY_ID" }
          secretAccessKeySecretKeyRef = { name = var.credentials_secret, key = "AWS_SECRET_ACCESS_KEY" }
        }
        restoreJob = { resources = { requests = { cpu = "10m", memory = "64Mi" } } }
      }
      # Sets root's password to the scratch one, as the backup comes with the live database's
      args         = ["--init-file=/etc/restore-test/init.sql"]
      volumeMounts = [{ name = "init", mountPath = "/etc/restore-test", readOnly = true }]
      metrics      = { enabled = false }
      # Without certificates from the operator, MariaDB makes its own, and clients check it using the password
      tls          = { enabled = false }
      resources    = { requests = { cpu = "10m", memory = "256Mi" } }
      nodeSelector = local.node_selector
      tolerations  = local.tolerations
      # The namespace requires these, and the operator's Job uses them too
      podSecurityContext = {
        runAsNonRoot = true
        # The image's mysql user
        runAsUser      = 999
        runAsGroup     = 999
        fsGroup        = 999
        seccompProfile = { type = "RuntimeDefault" }
      }
      securityContext = {
        allowPrivilegeEscalation = false
        capabilities             = { drop = ["ALL"] }
      }
    }
  }
}

resource "kubernetes_config_map_v1" "scripts" {
  metadata {
    name      = var.name
    namespace = local.namespace
  }

  data = {
    "restore.py"   = file("${path.module}/files/restore.py")
    "check.sh"     = file("${path.module}/files/check.sh")
    "mariadb.json" = jsonencode(local.mariadb)
  }
}

# MariaDBRestoreTestOverdue (in the kube-prometheus-stack module) fires if this hasn't succeeded in 8 days
resource "kubernetes_cron_job_v1" "restore_test" {
  metadata {
    name      = var.name
    namespace = local.namespace
  }

  spec {
    schedule                      = var.schedule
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
        # The restored database belongs to the Job, so this also deletes one that a failed test left
        ttl_seconds_after_finished = 86400

        template {
          metadata {
            # The network policy in the mariadb-operator module lets pods with this label connect
            labels = { "app.kubernetes.io/name" = "mariadb-restore-test" }
          }
          spec {
            service_account_name = local.service_account_name
            # Only the containers that use the API get a token, so not the one that handles the restored data
            automount_service_account_token = false
            restart_policy                  = "Never"
            # Time to clean up if it's stopped
            termination_grace_period_seconds = 120
            node_selector                    = local.node_selector

            dynamic "toleration" {
              for_each = local.tolerations
              content {
                key      = toleration.value.key
                operator = toleration.value.operator
                effect   = toleration.value.effect
              }
            }

            security_context {
              run_as_non_root = true
              # Any user will do, as long as they're all the same, so that they can share files
              run_as_user  = 1000
              run_as_group = 1000
              seccomp_profile {
                type = "RuntimeDefault"
              }
            }

            # The init containers restore the backup and check it, then the main one deletes it
            init_container {
              name    = "restore"
              image   = local.python_image
              command = ["python", "/scripts/restore.py", "restore"]

              env {
                name  = "NAMESPACE"
                value = local.namespace
              }
              env {
                name  = "SCRATCH_NAME"
                value = local.scratch_name
              }
              env {
                name  = "LIVE_NAMESPACE"
                value = var.live_namespace
              }
              env {
                name  = "LIVE_MARIADB"
                value = var.live_mariadb_name
              }
              env {
                name = "POD_NAME"
                value_from {
                  field_ref {
                    field_path = "metadata.name"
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
                # The provider sets this to false if it's left out, which the namespace doesn't allow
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
                name       = "api-token"
                mount_path = "/var/run/secrets/kubernetes.io/serviceaccount"
                read_only  = true
              }
              volume_mount {
                name       = "shared"
                mount_path = "/shared"
              }
            }
            init_container {
              name    = "check"
              image   = "mariadb:${local.mariadb_image_tag}"
              command = ["sh", "/scripts/check.sh"]

              env {
                name  = "MAX_AGE_HOURS"
                value = local.max_backup_age_hours
              }

              resources {
                requests = { cpu = "10m", memory = "32Mi" }
              }

              security_context {
                # The provider sets this to false if it's left out, which the namespace doesn't allow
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
                name       = "shared"
                mount_path = "/shared"
              }
            }
            container {
              name    = "delete"
              image   = local.python_image
              command = ["python", "/scripts/restore.py", "delete"]

              env {
                name  = "NAMESPACE"
                value = local.namespace
              }
              env {
                name  = "SCRATCH_NAME"
                value = local.scratch_name
              }

              resources {
                requests = { cpu = "10m", memory = "32Mi" }
              }

              security_context {
                # The provider sets this to false if it's left out, which the namespace doesn't allow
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
                name       = "api-token"
                mount_path = "/var/run/secrets/kubernetes.io/serviceaccount"
                read_only  = true
              }
            }

            volume {
              name = "scripts"
              config_map {
                name = kubernetes_config_map_v1.scripts.metadata[0].name
              }
            }
            volume {
              name = "api-token"
              projected {
                sources {
                  service_account_token {
                    path               = "token"
                    expiration_seconds = 3607
                  }
                }
                sources {
                  config_map {
                    name = "kube-root-ca.crt"
                    items {
                      key  = "ca.crt"
                      path = "ca.crt"
                    }
                  }
                }
              }
            }
            # Passes the password from one container to the next
            volume {
              name = "shared"
              empty_dir {
                medium = "Memory"
              }
            }
          }
        }
      }
    }
  }
}

# So that the test can copy the live database's settings. This doesn't let it read any Secrets or connect to it
resource "kubernetes_role_v1" "live_mariadb" {
  metadata {
    name      = "mariadb-restore-test-${var.name}"
    namespace = var.live_namespace
  }

  rule {
    api_groups     = ["k8s.mariadb.com"]
    resources      = ["mariadbs"]
    resource_names = [var.live_mariadb_name]
    verbs          = ["get"]
  }
}

resource "kubernetes_role_binding_v1" "live_mariadb" {
  metadata {
    name      = kubernetes_role_v1.live_mariadb.metadata[0].name
    namespace = var.live_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.live_mariadb.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.service_account_name
    namespace = local.namespace
  }
}

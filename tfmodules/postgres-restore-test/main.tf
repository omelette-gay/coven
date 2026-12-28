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

  # The ClusterImageCatalog the cnpg module makes (see ADR 009)
  image_catalog = "postgresql"
  postgresql_images = {
    for image in data.kubernetes_resource.image_catalog.object.spec.images : tostring(image.major) => image.image
  }

  namespace     = kubernetes_namespace_v1.restore_test.metadata[0].name
  barman_plugin = "barman-cloud.cloudnative-pg.io"
  job_labels    = { "app.kubernetes.io/name" = "postgres-restore-test" }

  # The user the PostgreSQL images run as
  postgres_uid = 26

  pod_fields = {
    NAMESPACE = "metadata.namespace"
    POD_NAME  = "metadata.name"
    JOB_NAME  = "metadata.labels['batch.kubernetes.io/job-name']"
    JOB_UID   = "metadata.labels['batch.kubernetes.io/controller-uid']"
  }

  # What each test restores into. restore.py adds its name, owner and password, and a target time if there is one
  clusters = {
    for name, db in var.databases : name => {
      apiVersion = "postgresql.cnpg.io/v1"
      kind       = "Cluster"
      spec = {
        instances             = 1
        enableSuperuserAccess = true
        imageCatalogRef = {
          apiGroup = "postgresql.cnpg.io"
          kind     = "ClusterImageCatalog"
          name     = local.image_catalog
          major    = tonumber(db.postgresql_major)
        }
        storage   = { size = db.storage_size }
        resources = { requests = { cpu = "15m", memory = "192Mi" } }
        affinity  = { nodeSelector = var.required_node_labels, tolerations = var.tolerations }
        bootstrap = { recovery = { source = "backup" } }
        # Only for recovery. The plugin must never be in the cluster's own `plugins`, or it would archive to the bucket
        externalClusters = [{
          name = "backup"
          plugin = {
            name = local.barman_plugin
            parameters = {
              barmanObjectName = name
              serverName       = "${db.cluster}-pg${db.postgresql_major}"
            }
          }
        }]
      }
    }
  }
}

data "kubernetes_resource" "image_catalog" {
  api_version = "postgresql.cnpg.io/v1"
  kind        = "ClusterImageCatalog"

  metadata {
    name = local.image_catalog
  }
}

resource "kubernetes_namespace_v1" "restore_test" {
  metadata {
    # PostgresRestoreTestOverdue, in the kube-prometheus-stack module, looks for the tests in this namespace
    name = "restore-test"
    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
    }
  }
}

# One credential that can read every database's backups, but not change them
module "backup_credentials" {
  source = "../backup-credentials"

  backup_bucket   = var.backup_bucket
  service_name    = var.service_name
  object_prefix   = "cnpg/"
  read_only       = true
  credential_type = "sa-key"
  k8s_namespace   = local.namespace
  k8s_secret_name = "backup-reader"
}

# Where each database's backups are. There's no retentionPolicy, as the databases' own ObjectStores clean up
resource "kubernetes_manifest" "object_store" {
  for_each = var.databases

  manifest = {
    apiVersion = "barmancloud.cnpg.io/v1"
    kind       = "ObjectStore"
    metadata = {
      name      = each.key
      namespace = local.namespace
    }
    spec = {
      configuration = {
        destinationPath = "gs://${var.backup_bucket}${coalesce(each.value.backup_path, "/cnpg/${each.value.namespace}/")}"
        googleCredentials = {
          applicationCredentials = {
            name = module.backup_credentials.k8s_secret_name
            key  = "APPLICATION_CREDENTIALS"
          }
        }
      }
      instanceSidecarConfiguration = {
        resources = { requests = { cpu = "10m", memory = "80Mi" } }
      }
    }
  }
}

# The restored data is real, so only the test and the CNPG operator can reach it
resource "kubernetes_network_policy_v1" "restored_databases" {
  metadata {
    name      = "restored-databases"
    namespace = local.namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]

    ingress {
      from {
        pod_selector {
          match_labels = local.job_labels
        }
      }
      ports {
        port     = "5432"
        protocol = "TCP"
      }
    }

    # The operator checks on each instance through its status port
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "cnpg-system" }
        }
      }
      ports {
        port     = "8000"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_service_account_v1" "restore_test" {
  metadata {
    name      = "restore-test"
    namespace = local.namespace
  }
}

resource "kubernetes_role_v1" "restore_test" {
  metadata {
    name      = "restore-test"
    namespace = local.namespace
  }

  rule {
    api_groups = ["postgresql.cnpg.io"]
    resources  = ["clusters"]
    verbs      = ["get", "create", "delete"]
  }
  # The restored database's password. Not get, as that would include the backup credentials
  rule {
    api_groups = [""]
    resources  = ["secrets"]
    verbs      = ["create"]
  }
}

resource "kubernetes_role_binding_v1" "restore_test" {
  metadata {
    name      = "restore-test"
    namespace = local.namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.restore_test.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.restore_test.metadata[0].name
    namespace = local.namespace
  }
}

resource "kubernetes_config_map_v1" "restore_test" {
  metadata {
    name      = "restore-test"
    namespace = local.namespace
  }

  data = merge(
    {
      "restore.py" = file("${path.module}/files/restore.py")
      "check.sh"   = file("${path.module}/files/check.sh")
    },
    { for name, cluster in local.clusters : "${name}.json" => jsonencode(cluster) },
  )
}

# PostgresRestoreTestOverdue (in the kube-prometheus-stack module) fires if one of these hasn't succeeded in 8 days
resource "kubernetes_cron_job_v1" "restore_test" {
  for_each = var.databases

  metadata {
    name      = each.key
    namespace = local.namespace
  }

  spec {
    schedule                      = each.value.schedule
    timezone                      = "Etc/UTC"
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 1
    failed_jobs_history_limit     = 1

    job_template {
      metadata {}
      spec {
        # The WireGuard tunnel dropping breaks a restore
        backoff_limit = 3
        # The restored cluster belongs to the Job, so this also deletes one that a failed test left
        ttl_seconds_after_finished = 86400

        template {
          metadata {
            labels = local.job_labels
          }
          spec {
            service_account_name = kubernetes_service_account_v1.restore_test.metadata[0].name
            restart_policy       = "Never"
            node_selector        = var.required_node_labels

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
              run_as_user     = local.postgres_uid
              run_as_group    = local.postgres_uid
              seccomp_profile {
                type = "RuntimeDefault"
              }
            }

            # The init containers restore the backup and check it, then the main one deletes it
            init_container {
              name    = "restore"
              image   = "python:${local.python_image_tag}"
              command = ["python", "/scripts/restore.py", "restore"]

              env {
                name  = "DATABASE"
                value = each.key
              }
              env {
                name  = "LIVE_NAMESPACE"
                value = each.value.namespace
              }
              env {
                name  = "LIVE_CLUSTER"
                value = each.value.cluster
              }
              env {
                name  = "PROMETHEUS_URL"
                value = var.prometheus_url
              }
              dynamic "env" {
                for_each = local.pod_fields
                content {
                  name = env.key
                  value_from {
                    field_ref {
                      field_path = env.value
                    }
                  }
                }
              }

              resources {
                requests = { cpu = "10m", memory = "32Mi" }
              }

              security_context {
                # The provider sets this to false if it is left out, which overrides the pod's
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

            init_container {
              name    = "check"
              image   = local.postgresql_images[each.value.postgresql_major]
              command = ["sh", "/scripts/check.sh"]

              dynamic "env" {
                for_each = local.pod_fields
                content {
                  name = env.key
                  value_from {
                    field_ref {
                      field_path = env.value
                    }
                  }
                }
              }

              resources {
                requests = { cpu = "10m", memory = "32Mi" }
              }

              security_context {
                # The provider sets this to false if it is left out, which overrides the pod's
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
              image   = "python:${local.python_image_tag}"
              command = ["python", "/scripts/restore.py", "delete"]

              dynamic "env" {
                for_each = local.pod_fields
                content {
                  name = env.key
                  value_from {
                    field_ref {
                      field_path = env.value
                    }
                  }
                }
              }

              resources {
                requests = { cpu = "10m", memory = "32Mi" }
              }

              security_context {
                # The provider sets this to false if it is left out, which overrides the pod's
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
            }

            volume {
              name = "scripts"
              config_map {
                name = kubernetes_config_map_v1.restore_test.metadata[0].name
              }
            }
            # Passes the password and the position to check from one container to the next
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

  depends_on = [
    kubernetes_manifest.object_store,
    kubernetes_network_policy_v1.restored_databases,
    kubernetes_role_binding_v1.restore_test,
  ]
}

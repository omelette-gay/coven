# Switches each PostgreSQL cluster's primary back to its preferred zone (the coven.omelette.gay/preferred-zone label)
# once it's safe to, after a rolling update, a failover, or a node being cordoned has moved it (see ADR 013).
# CNPGPrimaryOutsidePreferredZone fires if a primary stays elsewhere for longer than a few runs.

locals {
  # renovate: datasource=docker depName=python
  python_image_tag = "3.15.3-alpine3.25@sha256:13776e2caf0d34b5e76aedb7cec8682d4912b694e2cfda15ec7391124c1d211b"

  switch_to_preferred_zone = "switch-to-preferred-zone"
}

resource "kubernetes_service_account_v1" "switch_to_preferred_zone" {
  metadata {
    name      = local.switch_to_preferred_zone
    namespace = kubernetes_namespace_v1.cnpg.metadata[0].name
  }
}

resource "kubernetes_cluster_role_v1" "switch_to_preferred_zone" {
  metadata {
    name = local.switch_to_preferred_zone
  }

  rule {
    api_groups = ["postgresql.cnpg.io"]
    resources  = ["clusters"]
    verbs      = ["get", "list"]
  }
  rule {
    api_groups = ["postgresql.cnpg.io"]
    resources  = ["clusters/status"]
    verbs      = ["patch"]
  }
  rule {
    api_groups = [""]
    resources  = ["pods", "nodes"]
    verbs      = ["get", "list"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "switch_to_preferred_zone" {
  metadata {
    name = local.switch_to_preferred_zone
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.switch_to_preferred_zone.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.switch_to_preferred_zone.metadata[0].name
    namespace = kubernetes_service_account_v1.switch_to_preferred_zone.metadata[0].namespace
  }
}

resource "kubernetes_config_map_v1" "switch_to_preferred_zone" {
  metadata {
    name      = local.switch_to_preferred_zone
    namespace = kubernetes_namespace_v1.cnpg.metadata[0].name
  }

  data = {
    "switch-to-preferred-zone.py" = file("${path.module}/files/switch-to-preferred-zone.py")
  }
}

resource "kubernetes_cron_job_v1" "switch_to_preferred_zone" {
  metadata {
    name      = local.switch_to_preferred_zone
    namespace = kubernetes_namespace_v1.cnpg.metadata[0].name
  }

  spec {
    schedule                      = "*/5 * * * *"
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 1
    failed_jobs_history_limit     = 3

    job_template {
      metadata {}
      spec {
        # Cluster DNS may not be up yet when this runs just after a reboot
        backoff_limit = 3

        template {
          metadata {}
          spec {
            service_account_name = kubernetes_service_account_v1.switch_to_preferred_zone.metadata[0].name
            restart_policy       = "Never"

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
              name    = "switch"
              image   = "python:${local.python_image_tag}"
              command = ["python", "/script/switch-to-preferred-zone.py"]

              resources {
                requests = { cpu = "10m", memory = "32Mi" }
              }

              security_context {
                allow_privilege_escalation = false
                read_only_root_filesystem  = true
                capabilities {
                  drop = ["ALL"]
                }
              }

              volume_mount {
                name       = "script"
                mount_path = "/script"
                read_only  = true
              }
            }

            volume {
              name = "script"
              config_map {
                name = kubernetes_config_map_v1.switch_to_preferred_zone.metadata[0].name
              }
            }
          }
        }
      }
    }
  }
}

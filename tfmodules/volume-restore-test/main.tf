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
  image            = "python:${local.python_image_tag}"

  # Made by the longhorn module
  namespace = "volume-restore-test"

  # Longhorn renames a volume whose name is over 40 characters, so this is always 40 or less
  scratch_name = "restore-test-${substr(var.claim_name, 0, 18)}-${substr(sha256(var.claim_name), 0, 8)}"

  node_selector = var.zone == null ? {} : { "topology.kubernetes.io/zone" = var.zone }

  # So that it can run in a zone whose node is tainted (ADR 013)
  tolerations = var.zone == null ? [] : [{ key = "coven.omelette.gay/location", operator = "Exists", effect = "NoSchedule" }]
}

resource "kubernetes_config_map_v1" "scripts" {
  metadata {
    name      = var.claim_name
    namespace = local.namespace
  }

  data = {
    "restore.py" = file("${path.module}/files/restore.py")
    "check.py"   = file("${path.module}/files/check.py")

    # The pod that checks the restored volume. restore.py adds its name, its owner and the volume
    "pod.json" = jsonencode({
      apiVersion = "v1"
      kind       = "Pod"
      metadata = {
        # The network policy in the longhorn module cuts pods with this label off
        labels = { "app.kubernetes.io/name" = "volume-restore-check" }
      }
      spec = {
        restartPolicy                = "Never"
        automountServiceAccountToken = false
        nodeSelector                 = local.node_selector
        tolerations                  = local.tolerations
        # No fsGroup, as the kubelet would change every file on the volume before starting the pod
        securityContext = {
          runAsNonRoot   = true
          runAsUser      = 65534
          runAsGroup     = 65534
          seccompProfile = { type = "RuntimeDefault" }
        }
        containers = [{
          name      = "check"
          image     = local.image
          command   = ["python", "/scripts/check.py"]
          env       = var.may_be_empty ? [{ name = "MAY_BE_EMPTY", value = "true" }] : []
          resources = { requests = { cpu = "10m", memory = "32Mi" } }
          securityContext = {
            allowPrivilegeEscalation = false
            readOnlyRootFilesystem   = true
            capabilities             = { drop = ["ALL"] }
          }
          volumeMounts = [
            { name = "restored", mountPath = "/restored", readOnly = true },
            { name = "scripts", mountPath = "/scripts", readOnly = true },
          ]
        }]
        volumes = [{ name = "scripts", configMap = { name = var.claim_name } }]
      }
    })
  }
}

resource "kubernetes_cron_job_v1" "restore_test" {
  metadata {
    name      = var.claim_name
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
        backoff_limit = 3
        # Covers every attempt. Without it, one that hung would block the next test
        active_deadline_seconds = 14400
        # Also deletes what a crashed test left, as the restored claim belongs to the Job
        ttl_seconds_after_finished = 86400

        template {
          metadata {}
          spec {
            service_account_name = kubernetes_service_account_v1.restore_test.metadata[0].name
            restart_policy       = "Never"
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
              run_as_user     = 65534
              run_as_group    = 65534
              seccomp_profile {
                type = "RuntimeDefault"
              }
            }

            container {
              name    = "restore"
              image   = local.image
              command = ["python", "/scripts/restore.py"]

              env {
                name  = "CLAIM_NAMESPACE"
                value = var.claim_namespace
              }
              env {
                name  = "CLAIM_NAME"
                value = var.claim_name
              }
              env {
                name  = "SCRATCH_NAME"
                value = local.scratch_name
              }
              env {
                name  = "ZONE"
                value = var.zone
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
            }

            volume {
              name = "scripts"
              config_map {
                name = kubernetes_config_map_v1.scripts.metadata[0].name
              }
            }
          }
        }
      }
    }
  }
}

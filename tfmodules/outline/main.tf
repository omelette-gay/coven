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

locals {
  namespace = kubernetes_namespace_v1.outline.metadata[0].name

  # The database's PostgreSQL major version. Changing it upgrades the database in place, with downtime: read "Major
  # upgrades" in docs/backups-and-recovery.md first
  postgresql_major = "18"

  # Created by the CNPG cluster chart (release `db`), with the app user's credentials and connection details
  db_secret_name = "db-cluster-app"

  files_bucket = "outline"

  tls_secret_name = "outline-tls"
  trusted_ca_dir  = "/etc/outline-ca"

  http_port = 3000

  # Must match the labels app-template gives the outline controller's pods
  outline_pod_labels = { "app.kubernetes.io/instance" = "outline", "app.kubernetes.io/controller" = "outline" }
  traefik_pod_labels = { "app.kubernetes.io/name" = "traefik" }

  secret_env = {
    DATABASE_URL          = { name = local.db_secret_name, key = "uri" }
    REDIS_PASSWORD        = { name = module.valkey.password_secret_name, key = module.valkey.password_secret_key }
    SECRET_KEY            = { name = module.secret_key.k8s_secret_name, key = "secret_key" }
    UTILS_SECRET          = { name = module.utils_secret.k8s_secret_name, key = "utils_secret" }
    AWS_ACCESS_KEY_ID     = { name = module.object_store.credentials_secret_name, key = "RUSTFS_ACCESS_KEY" }
    AWS_SECRET_ACCESS_KEY = { name = module.object_store.credentials_secret_name, key = "RUSTFS_SECRET_KEY" }
    OIDC_CLIENT_ID        = { name = module.keycloak_client.k8s_secret_name, key = "client_id" }
    OIDC_CLIENT_SECRET    = { name = module.keycloak_client.k8s_secret_name, key = "client_secret" }
  }
}

# Names that are global rather than per namespace (Vault paths and roles, the Keycloak client ID and the backup path) are
# built from the namespace, so a second install in another namespace doesn't clash with the first
resource "kubernetes_namespace_v1" "outline" {
  metadata {
    name = var.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "baseline"
    }
  }
}

# Encrypts some of what Outline keeps in the database. NEVER rotate it: data encrypted with the old key can't be read
# with a new one, and a database restore needs it
module "secret_key" {
  source = "../generated-secret"

  hex_keys                 = { secret_key = 32 }
  vault_secret_name        = "${local.namespace}/secret-key"
  k8s_secret_name          = "outline-secret-key"
  k8s_namespace            = local.namespace
  k8s_service_account_name = "outline-secret-key"
  vault_role_name          = "${local.namespace}-secret-key"
}

module "utils_secret" {
  source = "../generated-secret"

  keys                     = { utils_secret = 64 }
  vault_secret_name        = "${local.namespace}/utils-secret"
  k8s_secret_name          = "outline-utils-secret"
  k8s_namespace            = local.namespace
  k8s_service_account_name = "outline-utils-secret"
  vault_role_name          = "${local.namespace}-utils-secret"
}

# Outline can't require a role or group claim, so anyone in the realm can log in. See docs/sso.md and the README.
module "keycloak_client" {
  source = "../keycloak-client"

  keycloak_url        = var.keycloak_url
  secret_revision     = var.keycloak_secret_revision
  keycloak_realm      = var.keycloak_realm
  client_id           = local.namespace
  client_name         = "Outline"
  valid_redirect_uris = ["https://${var.host}/auth/oidc.callback"]
  # Outline logs out of Keycloak too, and Keycloak refuses that without this
  valid_post_logout_redirect_uris = ["https://${var.host}"]
  k8s_namespace                   = local.namespace
  k8s_secret_name                 = "outline-oidc"
}

# The GCP service account key the Barman Cloud plugin uses to write backups and WAL to GCS, as for Keycloak. It only
# works in Outline's folder.
module "backup_gcp_credentials" {
  source = "../backup-credentials"
  count  = var.backup_bucket != null ? 1 : 0

  backup_bucket   = var.backup_bucket
  service_name    = "outline"
  object_prefix   = "cnpg/${local.namespace}/"
  credential_type = "sa-key"
  k8s_namespace   = local.namespace
  k8s_secret_name = "outline-gcp-backup-creds"
}

# Everything except attachments, including the MCP OAuth server's tokens
resource "helm_release" "db" {
  name        = "db"
  namespace   = local.namespace
  repository  = "https://cloudnative-pg.github.io/charts"
  chart       = "cluster"
  version     = "0.9.0"
  atomic      = true
  wait        = true
  max_history = 10

  # Two values documents, which Helm merges deeply, so the backup settings can add to `cluster`
  values = concat(
    [yamlencode({
      version = { postgresql = local.postgresql_major }
      cluster = {
        instances = var.postgresql_instances
        resources = { requests = { cpu = "15m", memory = "160Mi" } }
        imageCatalogRef = {
          kind = "ClusterImageCatalog"
          name = var.postgresql_image_catalog
        }
        initdb = {
          database = "outline"
        }
        storage = {
          size = var.postgresql_storage_size
        }
        monitoring = {
          enabled = true
          # CNPGClusterHAWarning fires whenever there are fewer than 2 standbys, so with fewer than 3 instances it
          # never stops. It comes back if the cluster is given 3 or more. CNPGClusterHACritical still fires if there's
          # no standby. CNPGClusterHighReplicationLag has the same expression as
          # CNPGClusterPhysicalReplicationLagWarning, and the logical replication rules have nothing to watch, as we
          # have no subscriptions
          prometheusRule = {
            excludeRules = concat(
              [
                "CNPGClusterHighReplicationLag",
                "CNPGClusterLogicalReplicationErrors",
                "CNPGClusterLogicalReplicationErrorsCritical",
                "CNPGClusterLogicalReplicationLagging",
                "CNPGClusterLogicalReplicationLaggingCritical",
                "CNPGClusterLogicalReplicationStopped",
                "CNPGClusterLogicalReplicationStoppedCritical",
              ],
              var.postgresql_instances < 3 ? ["CNPGClusterHAWarning"] : [],
            )
          }
        }
      }
    })],
    # with no backup bucket (the testlab), the database isn't backed up
    var.backup_bucket == null ? [] : [yamlencode({
      cluster = {
        plugins = [{
          name = "barman-cloud.cloudnative-pg.io"
          parameters = {
            # An upgrade to a new major starts a new database system, whose WAL would overwrite the old one's in the same
            # archive, so each major archives under its own name (see docs/backups-and-recovery.md)
            serverName = "db-cluster-pg${local.postgresql_major}"
          }
        }]
      }
      backups = {
        enabled = true
        method  = "plugin"
        # The Barman Cloud plugin's sidecar in each instance pod, which uses more during backups
        instanceSidecarConfiguration = { resources = { requests = { cpu = "10m", memory = "48Mi" } } }
        pluginConfiguration = {
          name = "barman-cloud.cloudnative-pg.io"
        }
        provider = "google"
        google = {
          bucket = var.backup_bucket
          path   = "/cnpg/${local.namespace}/"
        }
        secret = {
          create = false
          name   = module.backup_gcp_credentials[0].k8s_secret_name
        }
        # Staggered from Keycloak (08:30 and 20:30), Vikunja (09:00 and 21:00), GlitchTip (09:30 and 21:30) and Grist
        # (10:00 and 22:00)
        scheduledBackups = [{
          name                 = "daily-backup"
          schedule             = "0 30 10,22 * * *"
          backupOwnerReference = "self"
          method               = "plugin"
          pluginConfiguration = {
            name = "barman-cloud.cloudnative-pg.io"
          }
        }]
      }
    })]
  )
}

# Browsers upload and download attachments directly with presigned URLs, so the bucket is served on its own public host.
# It stays private: every request needs a signature
module "object_store" {
  source = "../object-store"

  name                        = "outline"
  namespace                   = local.namespace
  buckets                     = [local.files_bucket]
  storage_size                = var.files_storage_size
  memory_request              = "96Mi"
  longhorn_recurring_job_name = var.longhorn_recurring_job_name

  public_api = {
    host                 = var.files_host
    cluster_issuer       = var.cluster_issuer
    buckets              = [local.files_bucket]
    cors_allowed_origins = ["https://${var.host}"]
  }
}

# Unlike Grist's, it has no volume: logins are signed cookies and OAuth tokens are in the database, so nothing here needs
# to survive a restart
module "valkey" {
  source = "../valkey"

  namespace = local.namespace
}

resource "helm_release" "outline" {
  name        = "outline"
  namespace   = local.namespace
  repository  = "https://bjw-s-labs.github.io/helm-charts"
  chart       = "app-template"
  version     = "5.4.0"
  atomic      = true
  wait        = true
  timeout     = 600
  max_history = 10

  values = [
    yamlencode({
      controllers = {
        outline = {
          strategy = "RollingUpdate"
          rollingUpdate = {
            maxSurge       = 1
            maxUnavailable = 0
          }

          pod = {
            # Restart when the Keycloak client secret is rotated, as Outline only reads it when it starts
            annotations = {
              "omelette.gay/keycloak-secret-revision" = tostring(var.keycloak_secret_revision)
            }
            labels      = module.valkey.client_pod_labels
            hostAliases = var.host_aliases

            # Run in the same location as the database's primary, so queries don't cross the link between the nodes.
            # Only checked at scheduling, so after a failover Outline stays put until it next restarts
            affinity = {
              podAffinity = {
                requiredDuringSchedulingIgnoredDuringExecution = [{
                  labelSelector = {
                    matchLabels = {
                      "cnpg.io/cluster"      = "${helm_release.db.name}-cluster"
                      "cnpg.io/instanceRole" = "primary"
                    }
                  }
                  topologyKey = "topology.kubernetes.io/zone"
                }]
              }
            }
          }

          containers = {
            outline = {
              image = {
                repository = "outlinewiki/outline"
                # renovate: datasource=docker depName=outlinewiki/outline
                tag = "1.13.0"
              }

              env = merge(
                {
                  URL  = "https://${var.host}"
                  PORT = tostring(local.http_port)
                  # Each process has its own pool, so this keeps the pool below the total per pod
                  WEB_CONCURRENCY = "1"
                  ENABLE_UPDATES  = "false"

                  # Well under Postgres's 97, even with two pods during a rollout. See the Vikunja connection exhaustion
                  # incident
                  DATABASE_CONNECTION_POOL_MAX = "20"
                  # Not verify-full, as Outline doesn't have CNPG's CA
                  PGSSLMODE = "require"

                  # Kubernetes fills in $(REDIS_PASSWORD) from the variable of that name, which has to come first
                  REDIS_URL = {
                    value     = "redis://${module.valkey.username}:$(REDIS_PASSWORD)@${module.valkey.host}:${module.valkey.port}"
                    dependsOn = "REDIS_PASSWORD"
                  }

                  # The public host, not the internal endpoint, as presigned URLs' signatures cover the host. The server
                  # reads and writes through it too
                  FILE_STORAGE                 = "s3"
                  FILE_STORAGE_UPLOAD_MAX_SIZE = tostring(var.upload_max_size)
                  AWS_S3_UPLOAD_BUCKET_URL     = module.object_store.public_endpoint
                  AWS_S3_UPLOAD_BUCKET_NAME    = local.files_bucket
                  AWS_S3_FORCE_PATH_STYLE      = "true"
                  AWS_S3_ACL                   = "private"
                  AWS_REGION                   = "us-east-1"

                  # Discovery also supplies the logout endpoint. OIDC_LOGOUT_URI is ignored when this is set
                  OIDC_ISSUER_URL   = "${var.keycloak_url}/realms/${var.keycloak_realm}"
                  OIDC_DISPLAY_NAME = "omelette.gay"

                  # claude.ai uses a Client ID Metadata Document instead. Outline can't limit which hosts those come
                  # from (see the README)
                  OAUTH_DISABLE_DCR = "true"

                  # No SMTP, deliberately: it would make emailed sign-in links a workspace setting we can't hold in code
                },
                { for name, ref in local.secret_env : name => { valueFrom = { secretKeyRef = ref } } },
                # Node reads extra CA certificates from this file as well as its own bundle
                var.trusted_ca_secret_name == null ? {} : {
                  NODE_EXTRA_CA_CERTS = "${local.trusted_ca_dir}/ca.crt"
                }
              )

              resources = {
                requests = { cpu = "15m", memory = "384Mi" }
              }

              # Keep serving while Traefik stops routing to the pod, so a rolling update doesn't drop requests
              lifecycle = {
                preStop = { sleep = { seconds = 5 } }
              }

              probes = {
                # A TCP check, so an outage of the database or Valkey makes the pod unready rather than restarting it
                liveness = {
                  enabled = true
                  custom  = true
                  spec = {
                    tcpSocket        = { port = local.http_port }
                    periodSeconds    = 30
                    failureThreshold = 3
                  }
                }
                # Also checks the database and Valkey
                readiness = {
                  enabled = true
                  custom  = true
                  spec = {
                    httpGet          = { path = "/_health", port = local.http_port }
                    periodSeconds    = 10
                    failureThreshold = 3
                  }
                }
                # Outline runs database migrations when it starts, which can take a while after an upgrade
                startup = {
                  enabled = true
                  custom  = true
                  spec = {
                    httpGet          = { path = "/_health", port = local.http_port }
                    periodSeconds    = 5
                    failureThreshold = 60
                  }
                }
              }
            }
          }
        }
      }

      service = {
        outline = {
          controller = "outline"
          ports = {
            http = { port = local.http_port }
          }
        }
      }

      ingress = {
        outline = {
          annotations = {
            "cert-manager.io/cluster-issuer"                   = var.cluster_issuer
            "traefik.ingress.kubernetes.io/router.middlewares" = "kube-system-redirect-https@kubernetescrd"
          }
          hosts = [{
            host  = var.host
            paths = [{ path = "/", pathType = "Prefix", service = { identifier = "outline", port = "http" } }]
          }]
          tls = [{ hosts = [var.host], secretName = local.tls_secret_name }]
        }
      }

      persistence = var.trusted_ca_secret_name == null ? {} : {
        trusted-ca = {
          type           = "secret"
          name           = var.trusted_ca_secret_name
          items          = [{ key = "ca.crt", path = "ca.crt" }]
          advancedMounts = { outline = { outline = [{ path = local.trusted_ca_dir, readOnly = true }] } }
        }
      }
    })
  ]

  depends_on = [helm_release.db, module.object_store, module.valkey]
}

# Outline fetches URLs on users' behalf (images pasted by link, claude.ai's client metadata document), so it needs HTTPS
# to the internet. Private ranges are excluded so a pasted link can't reach the cluster or the home network.
# It deliberately doesn't depend on the Outline release: a change to what Outline can reach has to be in place before
# new pods start, or they never become ready and the release waits until it times out
resource "kubernetes_network_policy_v1" "outline" {
  metadata {
    name      = "outline"
    namespace = local.namespace
  }

  spec {
    pod_selector {
      match_labels = local.outline_pod_labels
    }
    policy_types = ["Ingress", "Egress"]

    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = local.traefik_pod_labels
        }
      }
      ports {
        port     = tostring(local.http_port)
        protocol = "TCP"
      }
    }

    egress {
      to {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "k8s-app" = "kube-dns" }
        }
      }
      ports {
        port     = "53"
        protocol = "UDP"
      }
      ports {
        port     = "53"
        protocol = "TCP"
      }
    }

    egress {
      to {
        pod_selector {
          match_labels = { "cnpg.io/cluster" = "db-cluster" }
        }
      }
      ports {
        port     = "5432"
        protocol = "TCP"
      }
    }

    egress {
      to {
        pod_selector {
          match_labels = module.valkey.pod_labels
        }
      }
      ports {
        port     = tostring(module.valkey.port)
        protocol = "TCP"
      }
    }

    # Keycloak and RustFS, through their public hostnames. They resolve to Traefik's load balancer address, which
    # kube-proxy rewrites to a Traefik pod before the policy is checked
    egress {
      to {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = local.traefik_pod_labels
        }
      }
      ports {
        port     = "8443"
        protocol = "TCP"
      }
    }

    egress {
      to {
        ip_block {
          cidr = "0.0.0.0/0"
          except = [
            "10.0.0.0/8",
            "100.64.0.0/10",
            "169.254.0.0/16",
            "172.16.0.0/12",
            "192.168.0.0/16",
          ]
        }
      }
      ports {
        port     = "443"
        protocol = "TCP"
      }
    }
  }
}

# /_health rather than /, so a broken database or Valkey fails the probe too
resource "kubernetes_manifest" "probe" {
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "Probe"
    metadata = {
      name      = "outline-https"
      namespace = local.namespace
    }
    spec = {
      interval = "60s"
      module   = "http_2xx"
      prober   = var.blackbox_prober
      targets = {
        staticConfig = {
          static = ["https://${var.host}/_health"]
        }
      }
    }
  }

  depends_on = [helm_release.outline]
}

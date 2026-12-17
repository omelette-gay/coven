terraform {
  required_version = ">= 1.9.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.2.0"
    }
    keycloak = {
      source  = "keycloak/keycloak"
      version = ">= 5.9.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

locals {
  namespace = kubernetes_namespace_v1.grist.metadata[0].name

  # The home database's PostgreSQL major version. Changing it upgrades the database in place, with downtime: read "Major
  # upgrades" in docs/backups-and-recovery.md first
  postgresql_major = "18"

  # Created by the CNPG cluster chart (release `db`), with the app user's credentials and connection details
  db_secret_name = "db-cluster-app"

  docs_bucket = "grist-docs"

  # Grist wants the S3 endpoint's host and port separately
  docs_endpoint = regex("^https?://(?P<host>[^:/]+):(?P<port>[0-9]+)", module.object_store.endpoint)

  tls_secret_name = "grist-tls"
  trusted_ca_dir  = "/etc/grist-ca"

  http_port    = 8484
  metrics_port = 9102

  # Must match the labels app-template gives the grist controller's pods
  grist_pod_labels   = { "app.kubernetes.io/instance" = "grist", "app.kubernetes.io/controller" = "grist" }
  traefik_pod_labels = { "app.kubernetes.io/name" = "traefik" }

  secret_env = {
    TYPEORM_HOST                = { name = local.db_secret_name, key = "host" }
    TYPEORM_PORT                = { name = local.db_secret_name, key = "port" }
    TYPEORM_DATABASE            = { name = local.db_secret_name, key = "dbname" }
    TYPEORM_USERNAME            = { name = local.db_secret_name, key = "username" }
    TYPEORM_PASSWORD            = { name = local.db_secret_name, key = "password" }
    REDIS_PASSWORD              = { name = module.valkey.password_secret_name, key = module.valkey.password_secret_key }
    GRIST_SESSION_SECRET        = { name = module.session_secret.k8s_secret_name, key = "secret" }
    GRIST_DOCS_MINIO_ACCESS_KEY = { name = module.object_store.credentials_secret_name, key = "RUSTFS_ACCESS_KEY" }
    GRIST_DOCS_MINIO_SECRET_KEY = { name = module.object_store.credentials_secret_name, key = "RUSTFS_SECRET_KEY" }
    GRIST_OIDC_IDP_CLIENT_ID    = { name = module.keycloak_client.k8s_secret_name, key = "client_id" }
    GRIST_OIDC_IDP_CLIENT_SECRET = {
      name = module.keycloak_client.k8s_secret_name
      key  = "client_secret"
    }
  }
}

# Names that are global rather than per namespace (Vault paths and roles, the Keycloak client ID and the backup path) are
# built from the namespace, so a second install in another namespace doesn't clash with the first
resource "kubernetes_namespace_v1" "grist" {
  metadata {
    name = var.namespace
    labels = {
      # Grist's sandbox (gVisor) needs SYS_PTRACE, which `baseline` doesn't allow
      "pod-security.kubernetes.io/enforce" = "privileged"
    }
  }
}

# Signs Grist's session cookies. Increasing `revision` to rotate it logs everyone out
module "session_secret" {
  source = "../generated-secret"

  keys                     = { secret = 64 }
  vault_secret_name        = "${local.namespace}/session-secret"
  k8s_secret_name          = "grist-session-secret"
  k8s_namespace            = local.namespace
  k8s_service_account_name = "grist-session-secret"
  vault_role_name          = "${local.namespace}-session-secret"
}

# Grist identifies its install admin by email
data "keycloak_user" "admin" {
  realm_id = var.keycloak_realm
  username = var.admin_username
}

# Grist can't require a role or group claim, so anyone in the realm can log in. See docs/sso.md and the README.
module "keycloak_client" {
  source = "../keycloak-client"

  keycloak_url        = var.keycloak_url
  secret_revision     = var.keycloak_secret_revision
  keycloak_realm      = var.keycloak_realm
  client_id           = local.namespace
  client_name         = "Grist"
  valid_redirect_uris = ["https://${var.host}/oauth2/callback"]
  k8s_namespace       = local.namespace
  k8s_secret_name     = "grist-oidc"
}

# The GCP service account key the Barman Cloud plugin uses to write backups and WAL to GCS, as for Keycloak. It only
# works in Grist's folder.
module "backup_gcp_credentials" {
  source = "../backup-credentials"
  count  = var.backup_bucket != null ? 1 : 0

  backup_bucket   = var.backup_bucket
  service_name    = "grist"
  object_prefix   = "cnpg/${local.namespace}/"
  credential_type = "sa-key"
  k8s_namespace   = local.namespace
  k8s_secret_name = "grist-gcp-backup-creds"
}

# The home database: users, team sites, workspaces and who can access what. The documents themselves are in RustFS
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
        resources = { requests = { cpu = "10m", memory = "160Mi" } }
        imageCatalogRef = {
          kind = "ClusterImageCatalog"
          name = var.postgresql_image_catalog
        }
        initdb = {
          database = "grist"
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
        instanceSidecarConfiguration = { resources = { requests = { cpu = "10m", memory = "128Mi" } } }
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
        # Staggered from Keycloak (08:30 and 20:30), Vikunja (09:00 and 21:00) and GlitchTip (09:30 and 21:30)
        scheduledBackups = [{
          name                 = "daily-backup"
          schedule             = "0 0 10,22 * * *"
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

# The documents, in a versioned bucket: Grist requires versioning, and the old versions are each document's history
# (snapshots), which is how changes made by mistake, including by Claude through MCP, are undone
module "object_store" {
  source = "../object-store"

  name                        = "grist"
  namespace                   = local.namespace
  buckets                     = [local.docs_bucket]
  versioned_buckets           = [local.docs_bucket]
  storage_size                = var.documents_storage_size
  memory_request              = "224Mi"
  longhorn_recurring_job_name = var.longhorn_recurring_job_name
}

# Holds everyone's login sessions and, probably, the MCP OAuth server's refresh tokens (that's in the full edition, which
# isn't open source), so it keeps them on a volume: otherwise every restart, including node reboots, would log everyone
# out and make us reconnect Claude
module "valkey" {
  source = "../valkey"

  namespace    = local.namespace
  storage_size = "1Gi"
}

# Signing in at /boot with Grist's boot key logs you in as the install admin, whatever login system is configured, and
# the key is printed in the logs on every start and kept in the home database. Nothing we use is there, and in an
# emergency the key still works through a port-forward. Grist strips an /o/<site> prefix before routing, and Express
# matches paths case-insensitively, so both have to be covered
module "block_boot_path" {
  source = "../traefik-block-path"

  name            = "block-boot-path"
  namespace       = local.namespace
  host            = var.host
  path_regexp     = "^/(?i)(o/[^/]+/)?boot(/|$)"
  tls_secret_name = local.tls_secret_name
}

resource "helm_release" "grist" {
  name        = "grist"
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
        grist = {
          strategy = "RollingUpdate"
          rollingUpdate = {
            maxSurge       = 1
            maxUnavailable = 0
          }

          pod = {
            # Restart when the Keycloak client secret is rotated, as Grist only reads it when it starts
            annotations = {
              "omelette.gay/keycloak-secret-revision" = tostring(var.keycloak_secret_revision)
            }
            labels      = module.valkey.client_pod_labels
            hostAliases = var.host_aliases

            # Run in the same location as the database's primary, so queries don't cross the link between the nodes.
            # Only checked at scheduling, so after a failover Grist stays put until it next restarts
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
            grist = {
              image = {
                repository = "gristlabs/grist"
                # renovate: datasource=docker depName=gristlabs/grist
                tag = "1.7.23"
              }

              env = merge(
                {
                  APP_HOME_URL = "https://${var.host}"
                  # Team sites are at /o/<site>/ on the one host, rather than on subdomains, which would need a
                  # wildcard DNS record and certificate
                  GRIST_ORG_IN_PATH = "true"
                  GRIST_FORCE_LOGIN = "true"
                  # A new install's database marks Grist out of service until someone signs in at /boot and finishes a
                  # setup wizard. Everything the wizard sets is set here instead
                  GRIST_IN_SERVICE   = "true"
                  GRIST_DEFAULT_LANG = "en-GB"

                  # Personal sites have to stay on: Grist keeps its "Examples & Templates" workspace in its support
                  # user's personal site, which it only creates if they're enabled, and a new install won't start
                  # without it ("No example workspace available")
                  GRIST_PERSONAL_ORGS       = "true"
                  GRIST_ORG_CREATION_ANYONE = "true"
                  GRIST_ANON_PLAYGROUND     = "false"
                  GRIST_HIDE_UI_ELEMENTS    = "billing,multiAccounts,sendToDrive"
                  GRIST_TELEMETRY_LEVEL     = "off"

                  GRIST_LOG_AS_JSON                      = "true"
                  GRIST_PROMCLIENT_PORT                  = tostring(local.metrics_port)
                  GRIST_ALLOW_AUTOMATIC_VERSION_CHECKING = "false"

                  # Formulas are Python run on the server
                  GRIST_SANDBOX_FLAVOR = "gvisor"

                  TYPEORM_TYPE    = "postgres"
                  TYPEORM_LOGGING = "false"

                  # Kubernetes fills in $(REDIS_PASSWORD) from the variable of that name, which has to come first
                  REDIS_URL = {
                    value     = "redis://${module.valkey.username}:$(REDIS_PASSWORD)@${module.valkey.host}:${module.valkey.port}"
                    dependsOn = "REDIS_PASSWORD"
                  }

                  # Despite the names, these work with any S3-compatible store
                  GRIST_DOCS_MINIO_ENDPOINT       = local.docs_endpoint.host
                  GRIST_DOCS_MINIO_PORT           = local.docs_endpoint.port
                  GRIST_DOCS_MINIO_USE_SSL        = "0"
                  GRIST_DOCS_MINIO_BUCKET         = local.docs_bucket
                  GRIST_EXTERNAL_ATTACHMENTS_MODE = "snapshots"

                  GRIST_OIDC_IDP_ISSUER = "${var.keycloak_url}/realms/${var.keycloak_realm}"
                  GRIST_OIDC_IDP_SCOPES = "openid profile email"

                  # The MCP server and the OAuth server MCP clients log in through, both full edition features. Only
                  # claude.ai can identify itself, with a Client ID Metadata Document; nothing can register itself
                  GRIST_SERVER_EDITION          = "full"
                  GRIST_MCP_ENABLED             = "true"
                  GRIST_ENABLE_OIDC_SERVER      = "true"
                  GRIST_ENABLE_OIDC_DCR         = "false"
                  GRIST_OIDC_CIMD_ALLOWED_HOSTS = "claude.ai,claude.com"
                },
                { for name, ref in local.secret_env : name => { valueFrom = { secretKeyRef = ref } } },
                # Node reads extra CA certificates from this file as well as its own bundle
                var.trusted_ca_secret_name == null ? {} : {
                  NODE_EXTRA_CA_CERTS = "${local.trusted_ca_dir}/ca.crt"
                }
              )

              # Each open document has its own sandboxed Python process. The limit stops a runaway formula taking memory
              # from the rest of the node, as it runs code users supply (see docs/cluster-overview.md#resource-requests)
              resources = {
                requests = { cpu = "20m", memory = "480Mi" }
                limits   = { memory = "2Gi" }
              }

              # Keep serving while Traefik stops routing to the pod, so a rolling update doesn't drop requests
              lifecycle = {
                preStop = { sleep = { seconds = 5 } }
              }

              # gVisor's unprivileged mode, which the sandbox runs in, needs to trace the processes it sandboxes
              securityContext = {
                capabilities = { add = ["SYS_PTRACE"] }
              }

              probes = {
                liveness = {
                  enabled = true
                  custom  = true
                  spec = {
                    httpGet          = { path = "/status", port = local.http_port }
                    periodSeconds    = 30
                    failureThreshold = 3
                  }
                }
                # Also checks the home database and Valkey
                readiness = {
                  enabled = true
                  custom  = true
                  spec = {
                    httpGet          = { path = "/status?db=1&redis=1&timeout=5000", port = local.http_port }
                    periodSeconds    = 10
                    failureThreshold = 3
                  }
                }
                startup = {
                  enabled = true
                  custom  = true
                  spec = {
                    httpGet          = { path = "/status", port = local.http_port }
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
        grist = {
          controller = "grist"
          ports = {
            http    = { port = local.http_port }
            metrics = { port = local.metrics_port }
          }
        }
      }

      serviceMonitor = {
        grist = {
          service = { identifier = "grist" }
          endpoints = [{
            port          = "metrics"
            scheme        = "http"
            path          = "/metrics"
            interval      = "1m"
            scrapeTimeout = "10s"
          }]
        }
      }

      ingress = {
        grist = {
          annotations = {
            "cert-manager.io/cluster-issuer"                   = var.cluster_issuer
            "traefik.ingress.kubernetes.io/router.middlewares" = "kube-system-redirect-https@kubernetescrd"
          }
          hosts = [{
            host  = var.host
            paths = [{ path = "/", pathType = "Prefix", service = { identifier = "grist", port = "http" } }]
          }]
          tls = [{ hosts = [var.host], secretName = local.tls_secret_name }]
        }
      }

      persistence = merge(
        {
          # A local working copy of open documents, which are kept in RustFS
          persist = {
            type           = "emptyDir"
            advancedMounts = { grist = { grist = [{ path = "/persist" }] } }
          }
        },
        var.trusted_ca_secret_name == null ? {} : {
          trusted-ca = {
            type           = "secret"
            name           = var.trusted_ca_secret_name
            items          = [{ key = "ca.crt", path = "ca.crt" }]
            advancedMounts = { grist = { grist = [{ path = local.trusted_ca_dir, readOnly = true }] } }
          }
        }
      )
    })
  ]

  # Plans are posted on pull requests in a public repository, so the admin's email is kept out of them
  set_sensitive = [{
    name  = "controllers.grist.containers.grist.env.GRIST_ADMIN_EMAIL"
    value = data.keycloak_user.admin.email
  }]

  depends_on = [helm_release.db, module.object_store, module.valkey, module.block_boot_path]
}

# Formulas have no network in the sandbox, so this is for the Grist server itself, which holds the database password, S3
# keys and session secret, and makes requests on users' behalf (webhooks). It needs HTTPS to the internet to fetch
# claude.ai's client metadata document when Claude connects over MCP; private ranges are excluded so a webhook can't
# reach the cluster or the home network.
# It deliberately doesn't depend on the Grist release: a change to what Grist can reach has to be in place before new
# pods start, or they never become ready and the release waits until it times out
resource "kubernetes_network_policy_v1" "grist" {
  metadata {
    name      = "grist"
    namespace = local.namespace
  }

  spec {
    pod_selector {
      match_labels = local.grist_pod_labels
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

    # Each pod forwards requests for a document to whichever pod has it open, so during a rolling update the new pod
    # sends requests to the old one
    ingress {
      from {
        pod_selector {
          match_labels = local.grist_pod_labels
        }
      }
      ports {
        port     = tostring(local.http_port)
        protocol = "TCP"
      }
    }

    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "monitoring" }
        }
      }
      ports {
        port     = tostring(local.metrics_port)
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
          match_labels = local.grist_pod_labels
        }
      }
      ports {
        port     = tostring(local.http_port)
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

    egress {
      to {
        pod_selector {
          match_labels = module.object_store.pod_labels
        }
      }
      ports {
        port     = local.docs_endpoint.port
        protocol = "TCP"
      }
    }

    # Keycloak's hostname resolves to Traefik's load balancer address, which kube-proxy rewrites to a Traefik pod
    # before the policy is checked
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

resource "kubernetes_manifest" "probe" {
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "Probe"
    metadata = {
      name      = "grist-https"
      namespace = local.namespace
    }
    spec = {
      interval = "60s"
      module   = "http_2xx"
      prober   = var.blackbox_prober
      targets = {
        staticConfig = {
          static = ["https://${var.host}/status"]
        }
      }
    }
  }

  depends_on = [helm_release.grist]
}

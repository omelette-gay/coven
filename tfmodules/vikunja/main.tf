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
  namespace = kubernetes_namespace_v1.this.metadata[0].name

  # Vikunja's PostgreSQL major version. Changing it upgrades the database in place, with downtime: read "Major upgrades"
  # in docs/backups-and-recovery.md first
  postgresql_major = "18"

  # Created by the CNPG cluster chart (release `db`), with the app user's credentials and connection details
  db_secret_name = "db-cluster-app"

  # Key of the OpenID provider in Vikunja's config. It's part of the redirect URI, so changing it breaks SSO until the
  # Keycloak client is updated too
  oidc_provider = "keycloak"

  trusted_ca_dir = "/etc/vikunja-ca"

  files_bucket = "vikunja"

  # Created by cert-manager for the Ingress, and also used by the router that blocks the metrics path
  tls_secret_name = "vikunja-tls"

  mcp_path = "/api/v2/mcp"
  mcp_url  = "https://${var.host}${local.mcp_path}"

  # The user attribute holding each person's Vikunja token for MCP. It's added to the realm's user profile by the
  # platform stack (tfmodules/stack-platform/keycloak-user-profile.tf), so the names have to match
  mcp_token_attribute = "vikunja_mcp_token"

  # The gateway fetches Keycloak's signing keys in-cluster, so it doesn't need the public hostname or its CA
  keycloak_internal_url = "http://keycloak-keycloakx-http.keycloak.svc.cluster.local/auth"

  # Where claude.ai's custom connectors return to after logging in
  claude_callback_urls = [
    "https://claude.ai/api/mcp/auth_callback",
    "https://claude.com/api/mcp/auth_callback",
  ]
}

# Names that are global rather than per namespace (Vault paths and roles, the Keycloak client ID and the backup path) are
# built from the namespace, so a second install in another namespace doesn't clash with the first
resource "kubernetes_namespace_v1" "this" {
  metadata {
    name = var.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "baseline"
    }
  }
}

# Vikunja's service.secret, kept in Vault and synced by External Secrets Operator, so it isn't in Terraform state. It
# signs login sessions (JWTs), so increasing `revision` to rotate it logs everyone out.
module "service_secret" {
  source = "../generated-secret"

  keys                     = { secret = 64 }
  vault_secret_name        = "${local.namespace}/service-secret"
  k8s_secret_name          = "vikunja-service-secret"
  k8s_namespace            = local.namespace
  k8s_service_account_name = "vikunja-service-secret"
  vault_role_name          = "${local.namespace}-service-secret"
}

# Vikunja can't require a role or group claim, so anyone in the realm can log in and gets their own empty account.
# See docs/sso.md.
module "keycloak_client" {
  source = "../keycloak-client"

  keycloak_url        = var.keycloak_url
  secret_revision     = var.keycloak_secret_revision
  keycloak_realm      = var.keycloak_realm
  client_id           = local.namespace
  client_name         = "Vikunja"
  valid_redirect_uris = ["https://${var.host}/auth/openid/${local.oidc_provider}"]
  k8s_namespace       = local.namespace
  k8s_secret_name     = "vikunja-oidc"
}

# The GCP service account key the Barman Cloud plugin uses to write backups and WAL to GCS, as for Keycloak. It only
# works in Vikunja's folder.
module "backup_gcp_credentials" {
  source = "../backup-credentials"
  count  = var.backup_bucket != null ? 1 : 0

  backup_bucket   = var.backup_bucket
  service_name    = "vikunja"
  object_prefix   = "cnpg/${local.namespace}/"
  credential_type = "sa-key"
  k8s_namespace   = local.namespace
  k8s_secret_name = "vikunja-gcp-backup-creds"
}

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
        resources = { requests = { cpu = "15m", memory = "176Mi" } }
        imageCatalogRef = {
          kind = "ClusterImageCatalog"
          name = var.postgresql_image_catalog
        }
        initdb = {
          database = "vikunja"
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
        instanceSidecarConfiguration = { resources = { requests = { cpu = "10m", memory = "80Mi" } } }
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
        # Staggered from Keycloak (08:30 and 20:30)
        scheduledBackups = [{
          name                 = "daily-backup"
          schedule             = "0 0 9,21 * * *"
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

# Task attachments, avatars and backgrounds, in S3 rather than on a volume mounted into Vikunja, so the app itself keeps
# no state on disk
module "object_store" {
  source = "../object-store"

  name                        = "vikunja"
  namespace                   = local.namespace
  buckets                     = [local.files_bucket]
  storage_size                = var.attachments_storage_size
  longhorn_recurring_job_name = var.longhorn_recurring_job_name
}

# Hides Vikunja's metrics from the web. Prometheus scrapes them inside the cluster.
module "block_metrics_path" {
  source = "../traefik-block-path"

  namespace       = local.namespace
  host            = var.host
  path_regexp     = "^/api/v1/metrics"
  tls_secret_name = local.tls_secret_name
}

resource "helm_release" "this" {
  name        = "vikunja"
  namespace   = local.namespace
  repository  = "oci://ghcr.io/go-vikunja/helm-chart"
  chart       = "vikunja"
  version     = "2.6.0"
  atomic      = true
  wait        = true
  timeout     = 600
  max_history = 10

  values = [
    yamlencode({
      vikunja = {
        # Restart when the Keycloak client secret is rotated, as Vikunja only reads it when it starts
        podAnnotations = {
          "omelette.gay/keycloak-secret-revision" = tostring(var.keycloak_secret_revision)
        }

        hostAliases = var.host_aliases

        resources = { requests = { cpu = "10m", memory = "144Mi" } }

        # Run in the same location as the database's primary, so queries don't cross the link between the nodes. Only
        # checked at scheduling, so after a failover Vikunja stays put until it next restarts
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

        persistence = merge(
          {
            # Files are in RustFS, and the database is in Postgres, not SQLite
            data = {
              enabled = false
            }
            database = {
              enabled = false
            }
          },
          var.trusted_ca_secret_name == null ? {} : {
            trusted-ca = {
              enabled   = true
              type      = "secret"
              name      = var.trusted_ca_secret_name
              mountPath = local.trusted_ca_dir
              readOnly  = true
              items     = [{ key = "ca.crt", path = "ca.crt" }]
            }
          }
        )

        ingress = {
          main = {
            enabled = true
            annotations = {
              "cert-manager.io/cluster-issuer"                   = var.cluster_issuer
              "traefik.ingress.kubernetes.io/router.middlewares" = "kube-system-redirect-https@kubernetescrd"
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
        }

        serviceMonitor = {
          main = {
            enabled = true
            endpoints = [{
              port          = "http"
              scheme        = "http"
              path          = "/api/v1/metrics"
              interval      = "1m"
              scrapeTimeout = "10s"
            }]
          }
        }

        # Secrets and the OpenID client ID and secret come from the environment below. Vikunja merges environment
        # variables into this config, so the provider's other keys have to be here for those to land in it.
        configMaps = {
          config = {
            enabled = true
            data = {
              "config.yml" = yamlencode({
                service = {
                  publicurl          = "https://${var.host}/"
                  enableregistration = false
                  timezone           = "Europe/London"
                  # By default Vikunja uses the TCP peer, which is Traefik. Its pod IP changes on every restart, so
                  # trust the whole k3s pod network.
                  ipextractionmethod = "xff"
                  trustedproxies     = "10.42.0.0/16"
                }
                auth = {
                  local = {
                    enabled = false
                  }
                  openid = {
                    enabled = true
                    providers = {
                      (local.oidc_provider) = {
                        name                = "Keycloak"
                        authurl             = "${var.keycloak_url}/realms/${var.keycloak_realm}"
                        requireavailability = true
                      }
                    }
                  }
                }
                # The default of 100 open connections is more than Postgres allows (100 less its superuser slots), and
                # each task update's event handlers take their own connection, so a bulk update can exhaust the database
                database = {
                  maxopenconnections = 20
                  maxidleconnections = 5
                }
                files = {
                  type = "s3"
                  s3 = {
                    endpoint = module.object_store.endpoint
                    bucket   = local.files_bucket
                    # RustFS ignores the region, but the S3 client needs one to sign requests
                    region       = "us-east-1"
                    usepathstyle = true
                  }
                }
                mailer = {
                  enabled   = true
                  host      = var.smtp_host
                  port      = var.smtp_port
                  fromemail = var.sender_email
                }
                metrics = {
                  enabled = true
                }
              })
            }
          }
        }

        env = merge(
          {
            VIKUNJA_DATABASE_TYPE      = "postgres"
            VIKUNJA_DATABASE_HOST      = { valueFrom = { secretKeyRef = { name = local.db_secret_name, key = "host" } } }
            VIKUNJA_DATABASE_USER      = { valueFrom = { secretKeyRef = { name = local.db_secret_name, key = "username" } } }
            VIKUNJA_DATABASE_PASSWORD  = { valueFrom = { secretKeyRef = { name = local.db_secret_name, key = "password" } } }
            VIKUNJA_DATABASE_DATABASE  = { valueFrom = { secretKeyRef = { name = local.db_secret_name, key = "dbname" } } }
            VIKUNJA_SERVICE_SECRET     = { valueFrom = { secretKeyRef = { name = module.service_secret.k8s_secret_name, key = "secret" } } }
            VIKUNJA_FILES_S3_ACCESSKEY = { valueFrom = { secretKeyRef = { name = module.object_store.credentials_secret_name, key = "RUSTFS_ACCESS_KEY" } } }
            VIKUNJA_FILES_S3_SECRETKEY = { valueFrom = { secretKeyRef = { name = module.object_store.credentials_secret_name, key = "RUSTFS_SECRET_KEY" } } }

            "VIKUNJA_AUTH_OPENID_PROVIDERS_${upper(local.oidc_provider)}_CLIENTID"     = { valueFrom = { secretKeyRef = { name = module.keycloak_client.k8s_secret_name, key = "client_id" } } }
            "VIKUNJA_AUTH_OPENID_PROVIDERS_${upper(local.oidc_provider)}_CLIENTSECRET" = { valueFrom = { secretKeyRef = { name = module.keycloak_client.k8s_secret_name, key = "client_secret" } } }
          },
          # Go reads CA certificates from these directories as well as the image's bundle
          var.trusted_ca_secret_name == null ? {} : {
            SSL_CERT_DIR = local.trusted_ca_dir
          }
        )
      }
    })
  ]

  depends_on = [helm_release.db, module.object_store, module.block_metrics_path]
}

# The MCP server at /api/v2/mcp only takes Vikunja API tokens, and claude.ai's connectors need OAuth, so agentgateway
# takes over that path: MCP clients log in to Keycloak, and the gateway swaps their access token for the Vikunja token
# in their vikunja_mcp_token user attribute. See ADR 008 and the README.
module "mcp_keycloak_client" {
  source = "../keycloak-client"

  keycloak_url        = var.keycloak_url
  secret_revision     = var.mcp_keycloak_secret_revision
  keycloak_realm      = var.keycloak_realm
  client_id           = "${local.namespace}-mcp"
  client_name         = "Vikunja MCP (Claude)"
  valid_redirect_uris = local.claude_callback_urls
  k8s_namespace       = local.namespace
  k8s_secret_name     = "vikunja-mcp-oidc"
}

# Tokens for this client are only accepted by the gateway
resource "keycloak_openid_audience_protocol_mapper" "mcp" {
  realm_id                 = var.keycloak_realm
  client_id                = module.mcp_keycloak_client.id
  name                     = "mcp endpoint audience"
  included_custom_audience = local.mcp_url
  add_to_id_token          = false
  add_to_access_token      = true
}

# Only on this client, and only in access tokens: every other app would otherwise get everyone's Vikunja token
resource "keycloak_openid_user_attribute_protocol_mapper" "mcp_token" {
  realm_id            = var.keycloak_realm
  client_id           = module.mcp_keycloak_client.id
  name                = "vikunja mcp token"
  user_attribute      = local.mcp_token_attribute
  claim_name          = local.mcp_token_attribute
  add_to_id_token     = false
  add_to_access_token = true
  add_to_userinfo     = false
}

module "mcp_gateway" {
  source = "../agentgateway"

  name             = "vikunja-mcp"
  namespace        = local.namespace
  host             = var.host
  path             = local.mcp_path
  tls_secret_name  = local.tls_secret_name
  upstream_url     = "http://vikunja.${local.namespace}.svc.cluster.local:3456${local.mcp_path}"
  oidc_issuer      = "${var.keycloak_url}/realms/${var.keycloak_realm}"
  oidc_jwks_url    = "${local.keycloak_internal_url}/realms/${var.keycloak_realm}/protocol/openid-connect/certs"
  credential_claim = local.mcp_token_attribute

  depends_on = [helm_release.this]
}

resource "kubernetes_manifest" "probe" {
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "Probe"
    metadata = {
      name      = "vikunja-https"
      namespace = local.namespace
    }
    spec = {
      interval = "60s"
      module   = "http_2xx"
      prober   = var.blackbox_prober
      targets = {
        staticConfig = {
          static = ["https://${var.host}/"]
        }
      }
    }
  }

  depends_on = [helm_release.this]
}

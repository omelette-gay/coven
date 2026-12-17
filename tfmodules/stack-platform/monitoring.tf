# kube-prometheus-stack and Grafana are installed by bootstrap. This is what needs Vault or Keycloak, and the logging
# stack, which nothing in bootstrap depends on.

# Grafana's SSO client. Grafana's Helm values in bootstrap already point at this client and its Secret.
module "grafana_sso" {
  source = "../keycloak-client"

  keycloak_realm      = keycloak_realm.omelette_gay.id
  client_id           = "grafana"
  client_name         = "grafana"
  valid_redirect_uris = ["https://${var.grafana_host}/login/generic_oauth"]
  client_roles        = ["grafana-admin"]
  keycloak_url        = var.keycloak_url
  k8s_namespace       = local.namespaces.monitoring
  # Grafana reads this Secret by name: see grafana_oauth_secret in the kube-prometheus-stack module
  k8s_secret_name = "grafana-keycloak-creds"
  secret_revision = var.grafana_keycloak_secret_revision
}

# Not exhaustive, as the apps stack's sso-groups.tf manages the full list of the group's roles (see docs/sso.md)
resource "keycloak_group_roles" "admins_grafana" {
  realm_id   = keycloak_realm.omelette_gay.id
  group_id   = keycloak_group.admins.id
  role_ids   = [module.grafana_sso.role_ids["grafana-admin"]]
  exhaustive = false
}

# Checks over HTTPS that the services bootstrap installs are up (the HttpProbeFailed alert)
locals {
  probes = {
    keycloak = { namespace = local.namespaces.keycloak, url = "${var.keycloak_url}/realms/master/" }
    vault    = { namespace = local.namespaces.vault, url = "https://${var.vault_host}/ui/vault/auth" }
    grafana  = { namespace = local.namespaces.monitoring, url = "https://${var.grafana_host}/login" }
  }
}

# Grafana reads its SSO Secret, the Discord contact point and the Loki data source only when it starts, so these
# annotations on its pods restart it when the secret rotates or either ConfigMap changes. (Dashboards aren't here:
# their sidecar keeps running and Grafana rescans them.) Grafana is installed by bootstrap's kube-prometheus-stack
# (release kube-prometheus); Helm leaves the annotations alone.
resource "kubernetes_annotations" "grafana_sso_revision" {
  api_version = "apps/v1"
  kind        = "Deployment"
  metadata {
    name      = "kube-prometheus-grafana"
    namespace = local.namespaces.monitoring
  }
  template_annotations = {
    "omelette.gay/sso-secret-revision" = tostring(var.grafana_keycloak_secret_revision)
    # Not named after Discord: "discord" next to a 64-character hash looks like a Discord token to gitleaks, which then
    # stops CI posting the plan
    "omelette.gay/contact-point-hash"   = sha256(jsonencode(kubernetes_config_map_v1.grafana_discord_contact_point[*].data))
    "omelette.gay/loki-datasource-hash" = sha256(jsonencode(module.logging.grafana_datasource_data))
  }

  # Restart only once the secrets Grafana reads at startup are in place
  depends_on = [module.grafana_sso, module.discord_webhook, module.logging]
}

resource "kubernetes_manifest" "probe" {
  for_each = local.probes

  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "Probe"
    metadata = {
      name      = "${each.key}-https"
      namespace = each.value.namespace
    }
    spec = {
      interval = "60s"
      module   = "http_2xx"
      prober   = local.blackbox_prober
      targets = {
        staticConfig = {
          static = [each.value.url]
        }
      }
    }
  }
}

# Alerts go to Discord, through a webhook whose URL is in Vault. Alertmanager reads the URL from the Secret, and Grafana
# gets it as DISCORD_WEBHOOK_URL (see the kube-prometheus-stack module), which its contact point uses. The contact point
# is a ConfigMap, as Grafana's sidecars can't read Secrets.
module "discord_webhook" {
  source = "../vault-k8s-secret"
  count  = var.discord_alerts ? 1 : 0

  vault_secret_name             = "gitops/grafana-discord-notifier"
  vault_kv_mountpoint           = local.vault.kv_mountpoint
  vault_kubernetes_auth_backend = local.vault.kubernetes_auth_backend
  # Grafana reads this Secret by name: see discord_webhook_secret in the kube-prometheus-stack module
  k8s_secret_name          = "discord-alerting-webhook"
  k8s_namespace            = local.namespaces.monitoring
  k8s_service_account_name = "discord-alerting-webhook"
  vault_role_name          = "discord-alerting-webhook"
}

# Grafana reads this only when it starts, like the webhook URL
resource "kubernetes_config_map_v1" "grafana_discord_contact_point" {
  count = var.discord_alerts ? 1 : 0

  metadata {
    name      = "grafana-discord-contact-point"
    namespace = local.namespaces.monitoring
    labels    = { grafana_alert = "1" }
  }

  data = {
    "discord-contact-point.yaml" = <<-EOT
      apiVersion: 1
      contactPoints:
        - name: Discord
          receivers:
            - uid: discord
              type: discord
              settings:
                avatar_url: https://${var.grafana_host}/public/img/grafana_icon.svg
                url: $DISCORD_WEBHOOK_URL
                use_discord_username: true
              disableResolveMessage: false
    EOT
  }
}

locals {
  site_unreachable_cause = [
    { name = "chain", value = "site-unreachable" },
    { name = "chain_role", value = "cause" },
  ]
}

resource "kubernetes_manifest" "alertmanager_discord" {
  count = var.discord_alerts ? 1 : 0

  manifest = {
    apiVersion = "monitoring.coreos.com/v1alpha1"
    kind       = "AlertmanagerConfig"
    metadata = {
      name      = "alertmanager-discord-notifier"
      namespace = local.namespaces.monitoring
    }
    spec = {
      route = {
        # Watchdog always fires: it goes to this-is-fine instead, as its heartbeat (see below). InfoInhibitor only
        # exists to inhibit info alerts, so it goes nowhere
        matchers       = [{ name = "alertname", value = "Watchdog|InfoInhibitor", matchType = "!~" }]
        groupBy        = ["namespace", "alertname"]
        receiver       = "discord-receiver"
        repeatInterval = "7d"
        # A chain's cause and the knock-on alerts we still want to see arrive as one message. Prometheus adds the
        # chain labels (see values/alert-relabelling.yaml in the kube-prometheus-stack module)
        routes = [{
          matchers = [{ name = "chain", value = ".+", matchType = "=~" }]
          groupBy  = ["chain"]
        }]
      }
      # While a chain's cause fires, the alerts it causes that only repeat it are inhibited. Inhibited alerts are still
      # in Grafana (see docs/diagnosing-issues.md#inhibited-alerts). The severity ladder is in the chart's values
      inhibitRules = [
        # A site strix can't reach: its node's alerts
        {
          sourceMatch = local.site_unreachable_cause
          targetMatch = [{ name = "alertname", value = "KubeNodeNotReady|KubeNodeUnreachable|KubeNodeReadinessFlapping|KubeletInstanceUnreachable", matchType = "=~" }]
          equal       = ["location"]
        },
        # and the alerts that say we've lost redundancy, which don't say where. With two nodes, losing either one
        # sets them off. this-is-fine runs on grimhilde
        {
          sourceMatch = local.site_unreachable_cause
          targetMatch = [{ name = "alertname", value = "TargetDown|KubeDaemonSetRolloutStuck|LonghornVolumeStatusWarning|CNPGClusterHACritical|CNPGInstanceMetricsAbsent|CNPGClusterPhysicalReplicationLag(Warning|Critical)|ThisIsFineDown", matchType = "=~" }]
        },
      ]
      receivers = [{
        name = "discord-receiver"
        discordConfigs = [{
          apiURL = {
            name = module.discord_webhook[0].k8s_secret_name
            key  = "webhook_url"
          }
          # Go templates, kept in files so they can be tested with `amtool template render` (see
          # docs/cluster-overview.md#alerting). A broken one can stop notifications altogether
          title   = file("${path.module}/templates/discord-title.tmpl")
          message = templatefile("${path.module}/templates/discord-message.tmpl", { grafana_host = var.grafana_host })
        }]
      }]
    }
  }
}

# A dead man's switch for the alerting chain: posts to Discord when Alertmanager's Watchdog heartbeats stop
module "this_is_fine" {
  source = "../this-is-fine"
  count  = var.dead_mans_switch == null ? 0 : 1

  namespace              = local.namespaces.monitoring
  source_name            = var.dead_mans_switch.source_name
  required_node_labels   = var.dead_mans_switch.node_labels
  discord_webhook_secret = { name = module.discord_webhook[0].k8s_secret_name, key = "webhook_url" }

  vault_kv_mountpoint           = local.vault.kv_mountpoint
  vault_kubernetes_auth_backend = local.vault.kubernetes_auth_backend
}

module "logging" {
  source = "../logging"

  namespace           = local.namespaces.monitoring
  storage_size        = var.loki_storage_size
  chunks_cache_memory = var.loki_chunks_cache_memory

  loki_memory_request         = var.memory_requests.loki
  object_store_memory_request = var.memory_requests.loki_object_store
  alloy_memory_request        = var.memory_requests.alloy
  required_node_labels        = var.observability_node_labels

  vault_kv_mountpoint           = local.vault.kv_mountpoint
  vault_kubernetes_auth_backend = local.vault.kubernetes_auth_backend
}

# The service account key Grafana's database backs up to GCS with, which only works in its folder (see
# docs/backups-and-recovery.md)
module "grafana_backup_gcp_credentials" {
  source = "../backup-credentials"
  count  = var.backup_bucket != null ? 1 : 0

  backup_bucket                 = var.backup_bucket
  service_name                  = "grafana"
  object_prefix                 = "cnpg/grafana/"
  credential_type               = "sa-key"
  vault_kv_mountpoint           = local.vault.kv_mountpoint
  vault_kubernetes_auth_backend = local.vault.kubernetes_auth_backend
  k8s_namespace                 = local.namespaces.monitoring
  # Grafana's database reads this Secret by name: see backup_credentials_secret in the kube-prometheus-stack module
  k8s_secret_name = "grafana-gcp-backup-creds"
}

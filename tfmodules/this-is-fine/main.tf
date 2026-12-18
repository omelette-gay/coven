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
  name = "this-is-fine"
  # The chart's Service, which Alertmanager sends heartbeats to
  webhook_url = "http://${local.name}.${var.namespace}.svc:8080/webhook"
  # renovate: datasource=docker depName=ghcr.io/omelette-gay/this-is-fine
  image_tag = "1.0.0@sha256:00325a8f9d562c99b51ffebf7ce15d78e61ed2dd99fbf257352c3b684db31a90"
}

# The token Alertmanager sends with each heartbeat, so nothing else that can reach the Service can keep the alarm quiet
module "webhook_token" {
  source = "../generated-secret"

  keys                          = { token = 64 }
  vault_secret_name             = "gitops/this-is-fine-webhook-token"
  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
  k8s_secret_name               = "this-is-fine-webhook-token"
  k8s_namespace                 = var.namespace
  k8s_service_account_name      = "this-is-fine-webhook-token"
  vault_role_name               = "this-is-fine-webhook-token"
}

resource "helm_release" "this_is_fine" {
  name        = local.name
  namespace   = var.namespace
  repository  = "oci://ghcr.io/omelette-gay/charts"
  chart       = "this-is-fine"
  version     = "1.0.0"
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode({
    podLabels = { "app.kubernetes.io/part-of" = local.name }
    thisIsFine = {
      sourceName     = var.source_name
      timeout        = "5m"
      repeatInterval = "6h"
      webhookToken = {
        existingSecret = { name = module.webhook_token.k8s_secret_name, key = "token" }
      }
      notifier = "discord"
      discord = {
        webhookUrl = { existingSecret = var.discord_webhook_secret }
      }
    }
    image          = { tag = local.image_tag }
    serviceMonitor = { enabled = true }
    # Only Alertmanager, to send heartbeats, and Prometheus, to scrape the metrics, can connect. They use the same port
    networkPolicy = {
      enabled = true
      from = [for name in ["alertmanager", "prometheus"] : {
        namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = var.namespace } }
        podSelector       = { matchLabels = { "app.kubernetes.io/name" = name } }
      }]
    }
    # Sized from observed usage, about 26Mi
    resources    = { requests = { cpu = "5m", memory = "32Mi" } }
    nodeSelector = var.required_node_labels
    tolerations  = var.tolerations
  })]

  # The pod can't start until External Secrets has created the token's Secret
  depends_on = [module.webhook_token]
}

# Sends the always-firing Watchdog alert to this-is-fine, every minute, as its heartbeat. Only Watchdog, and only here:
# the Discord route leaves Watchdog out. Never silence Watchdog, as that stops the heartbeats too.
resource "kubernetes_manifest" "watchdog_route" {
  manifest = {
    apiVersion = "monitoring.coreos.com/v1alpha1"
    kind       = "AlertmanagerConfig"
    metadata = {
      name      = "watchdog-heartbeat"
      namespace = var.namespace
    }
    spec = {
      route = {
        matchers      = [{ name = "alertname", value = "Watchdog", matchType = "=" }]
        receiver      = "this-is-fine"
        groupWait     = "0s"
        groupInterval = "1m"
        # Shorter than groupInterval, so every group interval sends one. Alertmanager only repeats at a group interval,
        # once repeatInterval has fully passed, so with both at 1m each repeat falls just short and they come every 2m
        repeatInterval = "30s"
      }
      receivers = [{
        name = "this-is-fine"
        webhookConfigs = [{
          url = local.webhook_url
          # A resolved Watchdog isn't a heartbeat, so there's no need to send it
          sendResolved = false
          httpConfig = {
            authorization = {
              credentials = { name = module.webhook_token.k8s_secret_name, key = "token" }
            }
          }
        }]
      }]
    }
  }

  depends_on = [module.webhook_token]
}

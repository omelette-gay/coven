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

resource "kubernetes_namespace_v1" "vault" {
  metadata {
    name = var.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "baseline"
    }
  }
}

locals {
  # Created by cert-manager for the Ingress, and also used by the router that blocks the metrics path
  tls_secret_name = "vault-tls"
}

# Hides Vault's metrics from the web. Prometheus scrapes them inside the cluster.
module "block_metrics_path" {
  source = "../traefik-block-path"

  namespace       = kubernetes_namespace_v1.vault.metadata[0].name
  host            = var.host
  path_regexp     = "^/v1/sys/metrics"
  tls_secret_name = local.tls_secret_name
}

# Vault is configured by platform, through the vault provider, once it's been initialised and unsealed by hand. The chart
# doesn't restart Vault's pod when it's upgraded, so upgrades don't seal it: that only happens when the pod next restarts.
resource "helm_release" "vault" {
  name        = "vault"
  namespace   = kubernetes_namespace_v1.vault.metadata[0].name
  repository  = "https://helm.releases.hashicorp.com"
  chart       = "vault"
  version     = "0.35.0"
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode({
    global = {
      serverTelemetry = { prometheusOperator = true }
    }
    server = merge(
      {
        # The StatefulSet only updates its pod when the pod is deleted, so the label reaches it at the next restart
        extraLabels = { "app.kubernetes.io/part-of" = kubernetes_namespace_v1.vault.metadata[0].name }
        ingress = {
          enabled = true
          hosts   = [{ host = var.host }]
          annotations = {
            "cert-manager.io/cluster-issuer"                   = var.cluster_issuer
            "traefik.ingress.kubernetes.io/router.middlewares" = "kube-system-redirect-https@kubernetescrd"
          }
          tls = [{
            hosts      = [var.host]
            secretName = local.tls_secret_name
          }]
        }
        dataStorage = {
          labels = var.data_storage_labels
        }
        # The server updates OnDelete, so a change only takes effect when Vault next restarts (and needs unsealing)
        resources = { requests = { cpu = "20m", memory = var.memory_request } }
        standalone = {
          config = <<-EOT
            ui = true

            listener "tcp" {
              tls_disable = 1
              address = "[::]:8200"
              cluster_address = "[::]:8201"

              # Enable unauthenticated metrics access (necessary for Prometheus Operator)
              telemetry {
                unauthenticated_metrics_access = "true"
              }
            }

            telemetry {
              prometheus_retention_time = "30s",
              disable_hostname = true
            }

            storage "file" {
              path = "/vault/data"
            }
          EOT
        }
      },
      length(var.host_aliases) > 0 ? { hostAliases = var.host_aliases } : {},
    )
    ui = { enabled = true }
    # The chart's default is a hard anti-affinity, so a rollout's new pod can't start on the node the old one is on, and
    # with a single node (the testlab, or coven with a node down) the rollout never finishes. With one replica a soft
    # rule is enough.
    injector = {
      extraLabels = { "app.kubernetes.io/part-of" = kubernetes_namespace_v1.vault.metadata[0].name }
      resources   = { requests = { cpu = "10m", memory = "80Mi" } }
      affinity = {
        podAntiAffinity = {
          preferredDuringSchedulingIgnoredDuringExecution = [{
            weight = 100
            podAffinityTerm = {
              labelSelector = {
                matchLabels = {
                  "app.kubernetes.io/name"     = "vault-agent-injector"
                  "app.kubernetes.io/instance" = "vault"
                  component                    = "webhook"
                }
              }
              topologyKey = "kubernetes.io/hostname"
            }
          }]
        }
      }
    }
    serverTelemetry = {
      serviceMonitor = { enabled = true }
    }
  })]

  depends_on = [module.block_metrics_path]
}

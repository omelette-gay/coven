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

module "namespace" {
  source = "../namespace"

  name              = var.namespace
  allowed_hostnames = [var.host]
  # Vault is the only thing here, and nothing else in the namespace connects to it
  allow_same_namespace = false
}

moved {
  from = kubernetes_namespace_v1.vault
  to   = module.namespace.kubernetes_namespace_v1.this
}

locals {
  # Created by cert-manager for the Ingress, and also used by the router that blocks the metrics path
  tls_secret_name = "vault-tls"

  # Everything that connects to Vault, by namespace and pod labels. People and CI come through Traefik
  clients = [
    { namespace = "kube-system", pod_labels = { "app.kubernetes.io/name" = "traefik" } },
    { namespace = "monitoring", pod_labels = { "app.kubernetes.io/name" = "prometheus" } },
    { namespace = "external-secrets", pod_labels = { "app.kubernetes.io/name" = "external-secrets" } },
    # For certificates from the vault ClusterIssuer
    { namespace = "cert-manager", pod_labels = { "app.kubernetes.io/name" = "cert-manager" } },
  ]
}

# Hides Vault's metrics from the web. Prometheus scrapes them inside the cluster.
module "block_metrics_path" {
  source = "../traefik-block-path"

  namespace       = module.namespace.name
  host            = var.host
  path_regexp     = "^/v1/sys/metrics"
  tls_secret_name = local.tls_secret_name
}

# Vault is configured by platform, through the vault provider, once it's been initialised and unsealed by hand. The chart
# doesn't restart Vault's pod when it's upgraded, so upgrades don't seal it: that only happens when the pod next restarts.
resource "helm_release" "vault" {
  name        = "vault"
  namespace   = module.namespace.name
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
    server = {
      # The StatefulSet only updates its pod when the pod is deleted, so the label reaches it at the next restart
      extraLabels = { "app.kubernetes.io/part-of" = module.namespace.name }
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
      networkPolicy = {
        enabled = true
        ingress = [{
          from = [for client in local.clients : {
            namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = client.namespace } }
            podSelector       = { matchLabels = client.pod_labels }
          }]
          ports = [{ port = 8200, protocol = "TCP" }]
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
    }
    ui = { enabled = true }
    # Our apps get their secrets through External Secrets, so nothing needs the injector
    injector = { enabled = false }
    serverTelemetry = {
      serviceMonitor = { enabled = true }
    }
  })]

  depends_on = [module.block_metrics_path]
}

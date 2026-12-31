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

resource "kubernetes_namespace_v1" "this" {
  metadata {
    name = var.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "baseline"
    }
    annotations = merge(
      { "omelette.gay/allowed-ports" = "8800/UDP" }, # the chart's default
      var.host == null ? {} : { "omelette.gay/allowed-hostnames" = var.host },
    )
  }
}

# The server config goes into a Secret, as it can contain the server password, which is filled in from Vault. The chart
# copies the files in it over its own defaults
module "secret_store" {
  source = "../vault-k8s-secret"

  create_external_secret   = length(var.config) > 0
  k8s_secret_name          = "${var.instance_name}-config"
  template_data            = var.config
  vault_secret_name        = var.vault_secret_name
  k8s_namespace            = kubernetes_namespace_v1.this.metadata[0].name
  k8s_service_account_name = "${var.namespace}-${var.instance_name}-config"
  vault_role_name          = "${var.namespace}-${var.instance_name}-config"
}

locals {
  backup_labels = var.longhorn_recurring_job_name != null ? {
    "recurring-job.longhorn.io/source"                             = "enabled"
    "recurring-job.longhorn.io/${var.longhorn_recurring_job_name}" = "enabled"
  } : {}
}

resource "helm_release" "this" {
  name             = var.instance_name
  namespace        = kubernetes_namespace_v1.this.metadata[0].name
  create_namespace = false
  repository       = "https://omelette-gay.github.io/luna-multiplayer-helm-chart"
  chart            = "luna-multiplayer"
  version          = "2.0.1"
  atomic           = true
  max_history      = 10

  values = [
    yamlencode({
      podLabels = { "app.kubernetes.io/part-of" = kubernetes_namespace_v1.this.metadata[0].name }

      # Pinned by digest, which Renovate keeps up to date. Upstream only publishes `master` (a moving tag) and a few
      # release tags, and the running build doesn't match any release tag, so we track master.
      image = {
        # renovate: datasource=docker depName=ghcr.io/lunamultiplayer/lunamultiplayer/server
        tag        = "master@sha256:314f49a78904d1b1bb2ff57fe7a06339fb88b8b4dd8b0531c0c79ff62e554304"
        pullPolicy = "IfNotPresent"
      }

      resources = {
        requests = {
          cpu    = var.cpu_request
          memory = var.memory_request
        }
      }

      gameService = {
        type = "LoadBalancer"
      }

      webService = {
        # Without a hostname the ingress is disabled, and the chart ignores the other settings
        ingress = {
          enabled  = var.host != null
          hostname = var.host
          annotations = var.host != null ? {
            "cert-manager.io/cluster-issuer"                   = var.cluster_issuer
            "traefik.ingress.kubernetes.io/router.middlewares" = "kube-system-redirect-https@kubernetescrd"
          } : null
          tls = var.host != null ? [{
            hosts      = [var.host]
            secretName = "${var.instance_name}-ingress-tls"
          }] : null
        }
      }

      storage = {
        universe = {
          pvcLabels = local.backup_labels
        }
        plugins = {
          pvcLabels = local.backup_labels
        }
      }

      existingConfigSecret = module.secret_store.k8s_secret_name != null ? module.secret_store.k8s_secret_name : ""

      affinity = length(var.required_node_labels) > 0 ? {
        nodeAffinity = {
          requiredDuringSchedulingIgnoredDuringExecution = {
            nodeSelectorTerms = [
              {
                matchExpressions = [for key, value in var.required_node_labels : {
                  key      = key
                  operator = "In"
                  values   = [value]
                }]
              }
            ]
          }
        }
      } : {}
    })
  ]
}

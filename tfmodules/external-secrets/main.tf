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

  name                 = var.namespace
  default_deny_ingress = false
}

moved {
  from = kubernetes_namespace_v1.external_secrets
  to   = module.namespace.kubernetes_namespace_v1.this
}

# Syncs secrets from Vault into Kubernetes. It's here rather than in platform because platform creates SecretStores and
# ExternalSecrets with kubernetes_manifest, which needs the CRDs to exist when platform is planned (see ADR 002).
resource "helm_release" "external_secrets" {
  name        = "external-secrets"
  namespace   = module.namespace.name
  repository  = "https://charts.external-secrets.io"
  chart       = "external-secrets"
  version     = "3.0.0"
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode({
    serviceMonitor = { enabled = true }
    resources      = { requests = { cpu = "10m", memory = "128Mi" } }
    # The operator, webhook and certificate controller all take these
    global = { tolerations = var.tolerations }
    webhook = {
      serviceMonitor = { enabled = true }
      resources      = { requests = { cpu = "10m", memory = "80Mi" } }
    }
    certController = {
      serviceMonitor = { enabled = true }
      resources      = { requests = { cpu = "10m", memory = "144Mi" } }
    }
  })]
}

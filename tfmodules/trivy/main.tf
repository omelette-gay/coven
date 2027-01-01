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

  name = "trivy-system"
  # Trivy's node-collector Jobs, which check node configuration for the CIS compliance report, use the host PID
  # namespace and mount host paths
  pod_security         = "privileged"
  default_deny_ingress = false
}

moved {
  from = kubernetes_namespace_v1.trivy_system
  to   = module.namespace.kubernetes_namespace_v1.this
}

resource "helm_release" "trivy_operator" {
  name             = "trivy-operator"
  repository       = "https://aquasecurity.github.io/helm-charts"
  chart            = "trivy-operator"
  version          = "0.39.0"
  atomic           = true
  namespace        = module.namespace.name
  create_namespace = false
  max_history      = 10

  values = [
    yamlencode({
      serviceMonitor = {
        enabled = true
      }
      operator = {
        scanJobsConcurrentLimit = 2
        builtInTrivyServer      = true
      }
      trivyOperator = { scanJobTolerations = var.tolerations }
      nodeCollector = { tolerations = var.tolerations }
      trivy = {
        # Only report vulnerabilities that have a fixed version available, so the reports list things an image
        # update can actually clear, rather than CVEs nobody can act on yet
        ignoreUnfixed = true
        # The built-in server's memory jumps to about 800Mi while it updates its database, and settles at about 230Mi
        # (p95 over a week, December 2026). The scan jobs keep the chart's default resources.
        server = { resources = { requests = { cpu = "10m", memory = "280Mi" } } }
      }
      resources = { requests = { cpu = "30m", memory = "1088Mi" } }
    })
  ]
}

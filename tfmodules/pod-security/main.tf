terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# k3s creates these namespaces, so Terraform can only add labels to them. Every other namespace sets its Pod Security
# labels where Terraform creates it.
locals {
  k3s_namespaces = {
    # k3s's ServiceLB runs a pod per LoadBalancer service here, with hostPorts, NET_ADMIN and sysctls
    "kube-system"     = "privileged"
    "default"         = "baseline"
    "kube-public"     = "baseline"
    "kube-node-lease" = "baseline"
  }
}

resource "kubernetes_labels" "k3s_namespace" {
  for_each = local.k3s_namespaces

  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = each.key
  }
  labels = {
    "pod-security.kubernetes.io/enforce" = each.value
  }
}

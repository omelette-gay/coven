terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# Apps can't edit their own Namespace, so its labels and annotations can only be changed here
locals {
  annotations = merge(
    length(var.allowed_hostnames) == 0 ? {} : { "omelette.gay/allowed-hostnames" = join(",", var.allowed_hostnames) },
    length(var.allowed_ports) == 0 ? {} : { "omelette.gay/allowed-ports" = join(",", var.allowed_ports) },
    length(var.allowed_networks) == 0 ? {} : { "omelette.gay/allowed-networks" = join(",", var.allowed_networks) },
  )
}

resource "kubernetes_namespace_v1" "this" {
  metadata {
    name        = var.name
    labels      = { "pod-security.kubernetes.io/enforce" = var.pod_security }
    annotations = length(local.annotations) == 0 ? null : local.annotations
  }
}

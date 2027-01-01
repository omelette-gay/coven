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
    var.default_deny_egress ? { "omelette.gay/deny-egress" = "true" } : {},
  )
}

resource "kubernetes_namespace_v1" "this" {
  metadata {
    name        = var.name
    labels      = { "pod-security.kubernetes.io/enforce" = var.pod_security }
    annotations = length(local.annotations) == 0 ? null : local.annotations
  }
}

# Refuses traffic from other namespaces unless another policy allows it (ADR 017)
resource "kubernetes_network_policy_v1" "default_deny_ingress" {
  count = var.default_deny_ingress ? 1 : 0

  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }
}

resource "kubernetes_network_policy_v1" "allow_same_namespace" {
  count = var.default_deny_ingress && var.allow_same_namespace ? 1 : 0

  metadata {
    name      = "allow-same-namespace"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]

    ingress {
      from {
        pod_selector {}
      }
    }
  }
}

# Pods can still answer requests. The annotation above stops apps adding policies that allow egress (ADR 017)
resource "kubernetes_network_policy_v1" "default_deny_egress" {
  count = var.default_deny_egress ? 1 : 0

  metadata {
    name      = "default-deny-egress"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]
  }
}

# cert-manager runs a pod in the namespace to answer Let's Encrypt's challenge, each time a certificate is issued or
# renewed. Without this, renewals would fail weeks after the deny was added
resource "kubernetes_network_policy_v1" "allow_acme_challenges" {
  count = var.default_deny_ingress ? 1 : 0

  metadata {
    name      = "allow-acme-challenges"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = { "acme.cert-manager.io/http01-solver" = "true" }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "traefik" }
        }
      }
      ports {
        port     = "8089"
        protocol = "TCP"
      }
    }
  }
}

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
  # k3s keeps its CNI config and plugins here, not in the usual /etc/cni/net.d and /opt/cni/bin
  cni_config_dir = "/var/lib/rancher/k3s/agent/etc/cni/net.d"
  cni_bin_dir    = "/var/lib/rancher/k3s/data/cni/"
}

resource "kubernetes_namespace_v1" "multus" {
  metadata {
    name = var.namespace
    labels = {
      # Multus installs itself into the node's CNI directories, so it mounts host paths and runs privileged
      "pod-security.kubernetes.io/enforce" = "privileged"
    }
  }
}

# RKE2 releases the two charts together, so keep their versions the same (Renovate groups their updates)
resource "helm_release" "multus_crd" {
  name        = "multus-crd"
  namespace   = kubernetes_namespace_v1.multus.metadata[0].name
  repository  = "https://rke2-charts.rancher.io"
  chart       = "rke2-multus-crd"
  version     = "4.3.215"
  atomic      = true
  wait        = true
  max_history = 10
}

resource "helm_release" "multus" {
  name        = "multus"
  namespace   = kubernetes_namespace_v1.multus.metadata[0].name
  repository  = "https://rke2-charts.rancher.io"
  chart       = "rke2-multus"
  version     = "4.3.215"
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode({
    labels = { nodeSelector = var.required_node_labels }
    config = {
      cni_conf = {
        confDir             = local.cni_config_dir
        multusAutoconfigDir = local.cni_config_dir
        binDir              = local.cni_bin_dir
        kubeconfig          = "${local.cni_config_dir}/multus.d/multus.kubeconfig"
        # Leave Multus's config on the node when its pod stops. Without it, pods that start before Multus does, such as
        # after a reboot, would come up with no error but without their extra networks. With it, they wait for Multus.
        cleanupConfigOnExit = false
      }
    }
    pod = {
      resources = {
        enabled = true
        multus = {
          requests = { cpu = "10m", memory = "32Mi" }
          limits   = null
        }
      }
    }
  })]

  # Without the policy, any app could attach its pods to any network
  depends_on = [helm_release.multus_crd, kubernetes_manifest.networks_policy_binding]
}

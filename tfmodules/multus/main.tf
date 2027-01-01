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

  # nftables rules that come before every network policy's own, for IPv4 and IPv6
  network_policy_rules = concat(
    [
      # Routers and switches use IGMP to check who still wants multicast, and stop sending it if they get no answer
      "meta l4proto igmp accept",
    ],
    var.network_policy_mode == "enforce" ? [] : [
      # These come before the policies, so leave the ports used to discover devices out of the log
      "udp dport { 1900, 5353, 32768-60999 } accept",
      "limit rate 5/second burst 20 packets log prefix \"extra-network log: \"",
      "accept",
    ],
  )
}

module "namespace" {
  source = "../namespace"

  name = var.namespace
  # Multus installs itself into the node's CNI directories, so it mounts host paths and runs privileged
  pod_security         = "privileged"
  default_deny_ingress = false
}

moved {
  from = kubernetes_namespace_v1.multus
  to   = module.namespace.kubernetes_namespace_v1.this
}

# RKE2 releases the two charts together, so keep their versions the same (Renovate groups their updates)
resource "helm_release" "multus_crd" {
  name        = "multus-crd"
  namespace   = module.namespace.name
  repository  = "https://rke2-charts.rancher.io"
  chart       = "rke2-multus-crd"
  version     = "4.3.215"
  atomic      = true
  wait        = true
  max_history = 10
}

resource "helm_release" "multus" {
  name        = "multus"
  namespace   = module.namespace.name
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
    # Enforces MultiNetworkPolicies, which are NetworkPolicies for extra networks
    multiNetworkPolicy = {
      enabled        = true
      networkPlugins = ["macvlan"]
      # The v4 and v6 rules all go in the same chain, so these cover both
      customRules = { ingress = { v4 = join("\n", local.network_policy_rules) } }
    }
    pod = {
      resources = {
        enabled = true
        multiNetworkPolicy = {
          requests = { cpu = "10m", memory = "32Mi" }
          limits   = null
        }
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

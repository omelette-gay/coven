terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

resource "kubernetes_manifest" "network" {
  manifest = {
    apiVersion = "k8s.cni.cncf.io/v1"
    kind       = "NetworkAttachmentDefinition"
    metadata = {
      name      = var.name
      namespace = var.namespace
    }
    spec = {
      config = jsonencode({
        cniVersion = "1.0.0"
        name       = var.name
        plugins = [
          {
            type   = "macvlan"
            master = var.node_interface
            mode   = "bridge"
            mac    = var.mac_address
            ipam = {
              type      = "static"
              addresses = [{ address = "${var.ipv4_address}/${var.ipv4_prefix_length}" }]
              # The default route stays on the pod network. Discovery needs multicast (mDNS and SSDP) and broadcast
              routes = [
                { dst = "224.0.0.0/4" },
                { dst = "255.255.255.255/32" },
              ]
            }
          },
          {
            type = "tuning"
            sysctl = {
              # Accept the routes to Thread networks that border routers advertise, which Linux ignores by default
              "net.ipv6.conf.IFNAME.accept_ra_rt_info_max_plen" = "64"
            }
          },
        ]
      })
    }
  }
}

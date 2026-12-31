# Lets pods have a second network interface, such as one on the home network. Here rather than in platform because the
# networks are made with kubernetes_manifest, which needs the CRD to exist when they're planned (see ADR 002)
module "multus" {
  source = "../multus"

  required_node_labels = var.multus_node_labels
  network_policy_mode  = var.multus_network_policy_mode
}

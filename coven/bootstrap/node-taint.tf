# Keeps everything that doesn't need the home network, or tolerate the taint, off grimhilde (ADR 013). k3s only applies
# the node-taint in grimhilde's host_vars when the node registers, so this taints the node as it is. A NoSchedule taint
# doesn't evict anything already running there
resource "kubernetes_node_taint" "grimhilde_location" {
  metadata {
    name = "grimhilde.gs.omelette.gay"
  }
  taint {
    key    = "coven.omelette.gay/location"
    value  = "gs"
    effect = "NoSchedule"
  }
  field_manager = "terraform-node-taint"
}

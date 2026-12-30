output "name" {
  description = "Name of the network, for allowed_networks on the pod's app-namespace"
  # Not from the resource: that's made after the namespace, which needs this, so it would be a cycle
  value = var.name
}

variable "name" {
  description = "Name of the network, which the pod gives in its k8s.v1.cni.cncf.io/networks annotation"
  type        = string
}

variable "namespace" {
  description = "Namespace of the pod. Its omelette.gay/allowed-networks annotation has to list the network too"
  type        = string
}

variable "node_interface" {
  description = "The node's network interface on the home network, e.g. enp4s0"
  type        = string
}

variable "ipv4_address" {
  description = "The pod's address on the home network. Reserve it in the router's DHCP server for mac_address, so nothing else is given it"
  type        = string
  validation {
    condition     = can(cidrnetmask("${var.ipv4_address}/32"))
    error_message = "ipv4_address must be an IPv4 address, without a prefix length."
  }
}

variable "ipv4_prefix_length" {
  description = "Prefix length of the home network"
  type        = number
  default     = 24
}

variable "mac_address" {
  description = "The pod's MAC address on the home network. It's fixed so that its IPv6 addresses, which come from it, don't change. Use a locally administered one (starting 02)"
  type        = string
  validation {
    condition     = can(regex("^02(:[0-9a-f]{2}){5}$", var.mac_address))
    error_message = "mac_address must be a lowercase MAC address starting with 02."
  }
}

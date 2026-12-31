variable "namespace" {
  description = "Namespace to install Multus into. This module creates it"
  type        = string
  default     = "multus-system"
}

variable "network_policy_mode" {
  description = "`enforce` refuses inbound traffic to pods' extra networks unless it's allowed. `log` lets it through and logs it, for finding out what enforcing would break"
  type        = string
  validation {
    condition     = contains(["log", "enforce"], var.network_policy_mode)
    error_message = "network_policy_mode must be log or enforce."
  }
}

variable "required_node_labels" {
  description = "Node labels Multus must run on, e.g. { \"coven.omelette.gay/location\" = \"gs\" }. Pods that use an extra network must be pinned to the same nodes: on any other, they start without it"
  type        = map(string)
  validation {
    condition     = length(var.required_node_labels) > 0
    error_message = "required_node_labels must have at least one label."
  }
}

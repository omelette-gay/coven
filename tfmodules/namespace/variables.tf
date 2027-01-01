variable "name" {
  description = "Name of the namespace"
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.name)) && length(var.name) <= 63
    error_message = "name must be a DNS label (lowercase letters, digits and hyphens, at most 63 characters)."
  }
}

variable "allowed_hostnames" {
  description = "Every hostname the namespace is allowed to serve, including any this repo serves from it. This only permits them: the routes are made separately"
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for h in var.allowed_hostnames : can(regex("^([a-z0-9]([-a-z0-9]*[a-z0-9])?\\.)+[a-z0-9]([-a-z0-9]*[a-z0-9])?$", h))])
    error_message = "allowed_hostnames must be bare lowercase hostnames, without https://, wildcards or a trailing slash."
  }
}

variable "allowed_ports" {
  description = "Ports the namespace's LoadBalancer Services can use on the node, e.g. [\"25565/TCP\"]. Websites don't need any, as they go through Traefik. This only permits them: the firewall's list is in the inventory"
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for p in var.allowed_ports : can(regex("^[1-9][0-9]{0,4}/(TCP|UDP)$", p))])
    error_message = "allowed_ports must be a port and a protocol, e.g. 25565/TCP."
  }
}

variable "allowed_networks" {
  description = "Names of the extra networks the namespace's pods can use (see tfmodules/multus). This only permits them: make each with tfmodules/home-network-address"
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for n in var.allowed_networks : can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", n))])
    error_message = "allowed_networks must be names of networks in this namespace, without the namespace."
  }
}

variable "pod_security" {
  description = "Pod Security level for the namespace: `restricted`, `baseline` or `privileged`. Only use `privileged` for a service that needs it, with a comment saying why"
  type        = string
  default     = "baseline"
  validation {
    condition     = contains(["restricted", "baseline", "privileged"], var.pod_security)
    error_message = "pod_security must be restricted, baseline or privileged."
  }
}

variable "default_deny_ingress" {
  description = "Refuse traffic from other namespaces unless a NetworkPolicy allows it. Only turn this off for a namespace whose allows aren't in place yet"
  type        = bool
  default     = true
}

variable "allow_same_namespace" {
  description = "Let pods in the namespace connect to each other, when `default_deny_ingress` is on. Turn this off if the namespace has tighter policies, as it would undo them"
  type        = bool
  default     = true
}

variable "default_deny_egress" {
  description = "Stop pods connecting to anything, including DNS, and stop apps adding NetworkPolicies that allow it. Only for namespaces where nothing connects out, such as static sites"
  type        = bool
  default     = false
}

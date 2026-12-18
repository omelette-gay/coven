variable "namespace" {
  description = "Namespace to install the CloudNativePG operator into. This module creates it"
  type        = string
  default     = "cnpg-system"
}

variable "clusters_rollout_delay" {
  description = "Seconds the operator waits between rolling updates of different PostgreSQL clusters, e.g. after an image catalog update"
  type        = number
  default     = 300

  validation {
    condition     = var.clusters_rollout_delay >= 0 && floor(var.clusters_rollout_delay) == var.clusters_rollout_delay
    error_message = "clusters_rollout_delay must be a whole number of seconds, 0 or more."
  }
}

variable "instances_rollout_delay" {
  description = "Seconds the operator waits between restarting instances of the same PostgreSQL cluster during a rolling update"
  type        = number
  default     = 60

  validation {
    condition     = var.instances_rollout_delay >= 0 && floor(var.instances_rollout_delay) == var.instances_rollout_delay
    error_message = "instances_rollout_delay must be a whole number of seconds, 0 or more."
  }
}

variable "tolerations" {
  description = "Tolerations for the operator, the barman-cloud plugin and the switch-back job, so they can run on tainted nodes (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

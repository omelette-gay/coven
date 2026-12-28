variable "name" {
  description = "Name for the test, which its CronJob is named after. It has to be unique among the tests"
  type        = string
  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", var.name)) && length(var.name) <= 40
    error_message = "name must be lowercase letters, digits and hyphens, starting with a letter, and at most 40 characters."
  }
}

variable "claim_namespace" {
  description = "Namespace of the claim whose volume is backed up"
  type        = string
}

variable "claim_name" {
  description = "Name of the claim whose volume is backed up"
  type        = string
}

variable "schedule" {
  description = "When to run the test, as a five-field cron expression in UTC. Make it monthly, on a different night from the other volumes'"
  type        = string
}

variable "zone" {
  description = "Zone (topology.kubernetes.io/zone) to run the test in, or null for any"
  type        = string
  default     = null
}

variable "tolerations" {
  description = "Tolerations for the test, so it can run on tainted nodes (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

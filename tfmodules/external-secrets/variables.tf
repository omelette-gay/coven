variable "namespace" {
  description = "Namespace to install External Secrets Operator into. This module creates it"
  type        = string
  default     = "external-secrets"
}

variable "tolerations" {
  description = "Tolerations for every External Secrets component, so they can run on tainted nodes (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

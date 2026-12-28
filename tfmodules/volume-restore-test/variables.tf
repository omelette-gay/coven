variable "longhorn_namespace" {
  description = "Namespace Longhorn runs in, where its volumes and backups are"
  type        = string
}

variable "storage_class" {
  description = "StorageClass to give the restored volume's claim, as a real restore would. The volume isn't made from it"
  type        = string
  default     = "longhorn"
}

variable "vault_namespace" {
  description = "Namespace Vault runs in"
  type        = string
}

variable "vault_schedule" {
  description = "When to test Vault's volume, as a five-field cron expression in UTC. It has to be at least weekly, or VolumeRestoreTestOverdue fires"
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

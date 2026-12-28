variable "databases" {
  description = "The databases to test, keyed by a short name for each, which names its CronJob"
  type = map(object({
    # The live database, whose metrics say how far the restore should get
    namespace = string
    cluster   = string
    # The major version the backups are from. An upgrade starts a new archive, so change this along with the database's
    postgresql_major = string
    # Five-field cron expression in UTC
    schedule = string
    # At least the size of the live database's volume
    storage_size = optional(string, "8Gi")
    # The archive's folder in the bucket, for one that isn't /cnpg/<namespace>/
    backup_path = optional(string)
  }))

  validation {
    condition     = alltrue([for name, _ in var.databases : can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", name)) && length(name) <= 30])
    error_message = "Each name must be lowercase letters, digits and hyphens, starting with a letter, and at most 30 characters: the restored cluster is named after it, and CNPG only allows 50."
  }
}

variable "backup_bucket" {
  description = "GCS bucket the databases are backed up to"
  type        = string
}

variable "service_name" {
  description = "Name for the read-only backup credentials (see the backup-credentials module). It has to be unique in the GCP project"
  type        = string
  default     = "restore-test"
}

variable "required_node_labels" {
  description = "Node labels the tests and their volumes must run on, e.g. { \"topology.kubernetes.io/zone\" = \"gs\" }. Empty for any node"
  type        = map(string)
  default     = {}
}

variable "tolerations" {
  description = "Tolerations for the tests, so they can run on tainted nodes (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

variable "prometheus_url" {
  description = "Prometheus, which has the live databases' WAL positions"
  type        = string
  default     = "http://kube-prometheus-kube-prome-prometheus.monitoring.svc.cluster.local:9090"
}

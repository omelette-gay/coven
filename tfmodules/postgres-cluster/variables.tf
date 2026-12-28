variable "name" {
  description = "Helm release name. The database cluster is <name>-cluster, and its Services and Secrets are named after that"
  type        = string
  default     = "db"
}

variable "namespace" {
  description = "Namespace to create the database in, alongside the app that uses it"
  type        = string
}

variable "database" {
  description = "Name of the database to create"
  type        = string
}

variable "owner" {
  description = "Owner of the database, and the user in the app Secret. Null for the chart's default, the database's name"
  type        = string
  default     = null
}

variable "postgresql_major" {
  description = "PostgreSQL major version, whose image comes from the shared image catalog. Changing it upgrades the database in place, with downtime: read \"Major upgrades\" in docs/backups-and-recovery.md first"
  type        = string
}

variable "preferred_zone" {
  description = "Zone (topology.kubernetes.io/zone) the primary should normally be in, set as the coven.omelette.gay/preferred-zone label on the Cluster. The reboot play switches the primary back to it, and an alert fires when it's elsewhere (ADR 013). Null for no label"
  type        = string
  default     = null
}

variable "instances" {
  description = "Number of Postgres instances: one primary and the rest standbys"
  type        = number
  validation {
    condition     = var.instances >= 1 && floor(var.instances) == var.instances
    error_message = "instances must be a whole number of at least 1."
  }
}

variable "cpu_request" {
  description = "CPU request for each instance"
  type        = string
  default     = "15m"
}

variable "memory_request" {
  description = "Memory request for each instance, sized from observed usage"
  type        = string
}

variable "storage_size" {
  description = "Size of each instance's volume, or null for the chart's default (8Gi)"
  type        = string
  default     = null
}

variable "postgresql_parameters" {
  description = "Postgres settings to put in CNPG's include file, which wins over postgresql.conf"
  type        = map(string)
  default     = {}
}

variable "backup_bucket" {
  description = "GCS bucket to back the database up to with the Barman Cloud plugin, or null for no backups (as on the testlab)"
  type        = string
  default     = null
}

variable "backup_path" {
  description = "Folder in backup_bucket for this database's backups and WAL, or null for /cnpg/<namespace>/"
  type        = string
  default     = null
}

variable "backup_credentials_secret" {
  description = "Secret holding a service account key that can write to backup_path (see the backup-credentials module). Needed with a backup_bucket"
  type        = string
  default     = null
  validation {
    condition     = var.backup_bucket == null || var.backup_credentials_secret != null
    error_message = "backup_credentials_secret is needed with a backup_bucket."
  }
}

variable "backup_schedule" {
  description = "When to take base backups, as a six-field cron expression in UTC. Stagger it from the other databases'. Needed with a backup_bucket"
  type        = string
  default     = null
  validation {
    condition     = var.backup_bucket == null || var.backup_schedule != null
    error_message = "backup_schedule is needed with a backup_bucket: stagger it from the other databases'."
  }
}

variable "backup_sidecar_memory_request" {
  description = "Memory request for the Barman Cloud plugin's sidecar in each instance, which uses more during backups"
  type        = string
  default     = "48Mi"
}

variable "restore_test_schedule" {
  description = "When to test restoring the newest backup, as a five-field cron expression in UTC. Make it weekly, on a different night from the other databases'. Needed with a backup_bucket"
  type        = string
  default     = null
  validation {
    condition     = var.backup_bucket == null || var.restore_test_schedule != null
    error_message = "restore_test_schedule is needed with a backup_bucket: put it on a different night from the other databases'."
  }
}

variable "restore_test_credentials_secret" {
  description = "Secret in the postgres-restore-test namespace holding a service account key that can read backup_path (see test_restore in the backup-credentials module). Needed with a backup_bucket"
  type        = string
  default     = null
  validation {
    condition     = var.backup_bucket == null || var.restore_test_credentials_secret != null
    error_message = "restore_test_credentials_secret is needed with a backup_bucket."
  }
}

variable "restore_test_zone" {
  description = "Zone (topology.kubernetes.io/zone) to test restores in, or null for any"
  type        = string
  default     = null
}

variable "tolerations" {
  description = "Tolerations for the instances and restore tests, so they can run on each tainted node's location (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

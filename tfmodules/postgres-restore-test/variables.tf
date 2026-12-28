variable "name" {
  description = "Name for the test, which its CronJob and Jobs are named after. It has to be unique among the tests"
  type        = string
  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", var.name)) && length(var.name) <= 30
    error_message = "name must be lowercase letters, digits and hyphens, starting with a letter, and at most 30 characters: the restored cluster is named after it, and CNPG only allows 50."
  }
}

variable "live_namespace" {
  description = "The live database's namespace"
  type        = string
}

variable "live_cluster_name" {
  description = "Name of the live database's CNPG Cluster, whose metrics say how far the restore should get"
  type        = string
}

variable "postgresql_major" {
  description = "PostgreSQL major version the backups are from"
  type        = string
}

variable "postgresql_parameters" {
  description = "The live database's Postgres settings, in case the restored one needs them to start"
  type        = map(string)
  default     = {}
}

variable "backup_bucket" {
  description = "GCS bucket the database is backed up to"
  type        = string
}

variable "backup_path" {
  description = "The database's folder in backup_bucket, e.g. /cnpg/vikunja/"
  type        = string
}

variable "backup_server_name" {
  description = "Name of the database's archive in backup_path (the Barman Cloud plugin's serverName), e.g. db-cluster-pg18"
  type        = string
}

variable "credentials_secret" {
  description = "Secret in the postgres-restore-test namespace holding a service account key that can read backup_path (see test_restore in the backup-credentials module)"
  type        = string
}

variable "schedule" {
  description = "When to run the test, as a five-field cron expression in UTC. It has to be at least weekly, or PostgresRestoreTestOverdue fires"
  type        = string
}

variable "storage_size" {
  description = "Size of the restored database's volume: at least the size of the live one's"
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

variable "prometheus_url" {
  description = "Prometheus, which has the live database's WAL position"
  type        = string
  default     = "http://kube-prometheus-kube-prome-prometheus.monitoring.svc.cluster.local:9090"
}

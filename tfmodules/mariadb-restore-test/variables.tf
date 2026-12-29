variable "name" {
  description = "Name for the test, which its CronJob and Jobs are named after. It has to be unique among the tests"
  type        = string
  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", var.name)) && length(var.name) <= 30
    error_message = "name must be lowercase letters, digits and hyphens, starting with a letter, and at most 30 characters, as the names of what the operator makes for the restored database are based on it."
  }
}

variable "live_namespace" {
  description = "The live database's namespace"
  type        = string
}

variable "live_mariadb_name" {
  description = "Name of the live database's MariaDB, which the image, volume size and app's database name are taken from"
  type        = string
}

variable "backup_bucket" {
  description = "GCS bucket the database is backed up to"
  type        = string
}

variable "backup_prefix" {
  description = "The database's folder in backup_bucket, e.g. mariadb/chrisn-xyz/"
  type        = string
}

variable "credentials_secret" {
  description = "Secret in the mariadb-restore-test namespace holding HMAC credentials that can read backup_prefix (see test_restore in the backup-credentials module)"
  type        = string
}

variable "schedule" {
  description = "When to run the test, as a five-field cron expression in UTC. It has to be at least weekly, or MariaDBRestoreTestOverdue fires"
  type        = string
}

variable "zone" {
  description = "Zone (topology.kubernetes.io/zone) to run the test in, or null for any untainted node"
  type        = string
  default     = null
}

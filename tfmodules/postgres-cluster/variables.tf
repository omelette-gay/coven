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
  description = "PostgreSQL major version, whose image comes from image_catalog. Changing it upgrades the database in place, with downtime: read \"Major upgrades\" in docs/backups-and-recovery.md first"
  type        = string
}

variable "instances" {
  description = "Number of Postgres instances: one primary and the rest standbys"
  type        = number
  validation {
    condition     = var.instances >= 1 && floor(var.instances) == var.instances
    error_message = "instances must be a whole number of at least 1."
  }
}

variable "image_catalog" {
  description = "ClusterImageCatalog the Postgres image comes from"
  type        = string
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

variable "backup" {
  description = "Where to back the database up to with the Barman Cloud plugin, or null for no backups (as on the testlab). path is the folder in bucket, and credentials_secret the Secret holding a service account key that can write there (see the backup-credentials module). schedule is a six-field cron expression in UTC: stagger it from the other databases'"
  type = object({
    bucket                 = string
    path                   = string
    credentials_secret     = string
    schedule               = string
    sidecar_memory_request = optional(string, "48Mi")
  })
  default = null
}

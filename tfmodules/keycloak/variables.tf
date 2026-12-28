variable "namespace" {
  description = "Namespace to install Keycloak into. This module creates it"
  type        = string
  default     = "keycloak"
}

variable "url" {
  description = "Keycloak's base URL, including the path it's served under, e.g. https://auth.coven.omelette.gay/auth"
  type        = string
  validation {
    condition     = can(regex("^https://[^/]+/[^/].*[^/]$", var.url))
    error_message = "url must start with https://, include a path such as /auth, and have no trailing slash."
  }
}

variable "cluster_issuer" {
  description = "cert-manager ClusterIssuer for the TLS certificate. On the testlab this is the Vault issuer, which the platform stack makes, so the certificate is only issued once platform has been applied"
  type        = string
}

variable "bootstrap_admin_username" {
  description = "Username of the temporary admin Keycloak creates on its first start, if bootstrap_admin_password is set. The platform stack's root logs in as it for its first apply"
  type        = string
}

variable "bootstrap_admin_password" {
  description = "Only set this on the first apply of a fresh cluster. Keycloak creates a temporary admin with this password on its first start, which the platform stack uses to create the realm and Terraform's own user. Delete that admin and unset this once platform has been applied (see docs/bootstrapping.md). Ignored once Keycloak has an admin"
  type        = string
  default     = null
  sensitive   = true
}

variable "backup_bucket" {
  description = "GCS bucket the database backs up to, or null for no backups (as on the testlab)"
  type        = string
  default     = null
}

variable "backup_credentials_secret" {
  description = "Secret holding the GCP service account key the database backs up with, which the platform stack syncs from Vault under the same name (in keycloak.tf). Backups fail until it exists. Only used with a backup_bucket"
  type        = string
  default     = "keycloak-gcp-backup-creds"
}

variable "restore_test_credentials_secret" {
  description = "Secret in the postgres-restore-test namespace holding a key that can only read the backups, which the platform stack's backup-credentials module makes under the same name (in keycloak.tf). Restore tests fail until it exists. Only used with a backup_bucket"
  type        = string
  default     = "keycloak-gcp-restore-creds"
}

variable "postgresql_preferred_zone" {
  description = "Zone the database's primary should normally be in (see the postgres-cluster module), or null for none"
  type        = string
  default     = null
}

variable "postgresql_restore_test_zone" {
  description = "Zone to test restoring the database's backups in (see the postgres-cluster module), or null for any untainted node"
  type        = string
  default     = null
}

variable "postgresql_tolerations" {
  description = "Tolerations for the database's instances (see the postgres-cluster module). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

variable "postgresql_instances" {
  description = "Number of CNPG PostgreSQL instances. Keep it at 2 or more on coven, as the cluster chart's alerts expect a standby. The single-node testlab can use 1"
  type        = number
  default     = 2
  validation {
    condition     = var.postgresql_instances >= 1 && floor(var.postgresql_instances) == var.postgresql_instances
    error_message = "postgresql_instances must be a whole number of at least 1."
  }
}

variable "memory_request" {
  description = "Memory Keycloak requests. The default is sized from coven"
  type        = string
  default     = "1088Mi"
  nullable    = false
}

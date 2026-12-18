variable "namespace" {
  description = "Kubernetes namespace to create and install Outline into. Also used for the Vault secret paths and roles, the Keycloak client ID and the backup path, so a second install in another namespace doesn't clash with the first. Changing it on an existing install creates a new, empty one"
  type        = string
  default     = "outline"
  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.namespace)) && length(var.namespace) <= 63
    error_message = "namespace must be a DNS label (lowercase letters, digits and hyphens, at most 63 characters)."
  }
}

variable "host" {
  description = "Hostname Outline is served on"
  type        = string
  validation {
    condition     = can(regex("^([a-z0-9]([-a-z0-9]*[a-z0-9])?\\.)+[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.host))
    error_message = "host must be a bare hostname, without https:// or a trailing slash."
  }
}

variable "files_host" {
  description = "Hostname attachments are served on, from RustFS's S3 API. Browsers upload and download through it with presigned URLs, and the Outline server reads and writes through it too, so it must resolve inside the cluster"
  type        = string
  validation {
    condition     = can(regex("^([a-z0-9]([-a-z0-9]*[a-z0-9])?\\.)+[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.files_host))
    error_message = "files_host must be a bare hostname, without https:// or a trailing slash."
  }
}

variable "cluster_issuer" {
  description = "cert-manager ClusterIssuer used for the TLS certificates of host and files_host"
  type        = string
}

variable "keycloak_url" {
  description = "Keycloak base URL, including its base path if it has one (e.g. https://auth.coven.omelette.gay/auth)"
  type        = string
  validation {
    condition     = startswith(var.keycloak_url, "https://") && !endswith(var.keycloak_url, "/")
    error_message = "keycloak_url must start with https:// and have no trailing slash."
  }
}

variable "keycloak_realm" {
  description = "Keycloak realm used for Outline SSO"
  type        = string
}

variable "keycloak_secret_revision" {
  description = "Increase this to rotate Outline's Keycloak client secret. It writes a new secret to Keycloak and the Kubernetes Secret, and restarts Outline so it reads the new one"
  type        = number
  default     = 1
  validation {
    condition     = var.keycloak_secret_revision >= 1 && floor(var.keycloak_secret_revision) == var.keycloak_secret_revision
    error_message = "keycloak_secret_revision must be a whole number, 1 or more."
  }
}

variable "postgresql_preferred_zone" {
  description = "Zone the database's primary should normally be in (see the postgres-cluster module), or null for none"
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

variable "postgresql_storage_size" {
  description = "Persistent storage size for each PostgreSQL instance"
  type        = string
  default     = "5Gi"
  validation {
    condition     = can(regex("^[0-9]+(\\.[0-9]+)?(Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?$", var.postgresql_storage_size))
    error_message = "postgresql_storage_size must be a Kubernetes quantity, e.g. 5Gi."
  }
}

variable "backup_bucket" {
  description = "GCS bucket the database's base backups and WAL are archived to, or null for no backups (as on the testlab)"
  type        = string
  default     = null
}

variable "files_storage_size" {
  description = "Size of RustFS's volume, which holds attachments and images"
  type        = string
  default     = "10Gi"
  validation {
    condition     = can(regex("^[0-9]+(\\.[0-9]+)?(Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?$", var.files_storage_size))
    error_message = "files_storage_size must be a Kubernetes quantity, e.g. 5Gi."
  }
}

variable "upload_max_size" {
  description = "Largest attachment someone can upload, in bytes. Outline's own default is 1 MB"
  type        = number
  default     = 104857600
  validation {
    condition     = var.upload_max_size >= 1000000 && floor(var.upload_max_size) == var.upload_max_size
    error_message = "upload_max_size must be a whole number of bytes, at least 1000000."
  }
}

variable "longhorn_recurring_job_name" {
  description = "Longhorn recurring job to back RustFS's volume (the attachments) up with, e.g. nightly-backup. If null, attachments aren't backed up. Set it before first deploying: changing it later switches RustFS to a new, empty volume"
  type        = string
  default     = null
}

variable "blackbox_prober" {
  description = "Blackbox exporter that probes Outline over HTTPS (installed by the bootstrap stack)"
  type = object({
    url  = string
    path = string
  })
}

variable "host_aliases" {
  description = "Extra /etc/hosts entries for the Outline pod. Only for the testlab, where cluster DNS can't resolve Keycloak's hostname or files_host"
  type = list(object({
    ip        = string
    hostnames = list(string)
  }))
  default = []
}

variable "trusted_ca_secret_name" {
  description = "Secret in Outline's namespace whose ca.crt Outline should trust as well as Node's CA bundle. Only for the testlab, where Keycloak's and files_host's certificates come from Vault's private CA"
  type        = string
  default     = null
}

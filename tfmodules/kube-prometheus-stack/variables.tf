variable "namespace" {
  description = "Namespace to install into. It must already exist"
  type        = string
}

variable "cluster_domain" {
  description = "Domain the cluster's own services live under, which Grafana and Alertmanager send mail from"
  type        = string
}

variable "grafana_host" {
  description = "Hostname for Grafana"
  type        = string
}

variable "cluster_issuer" {
  description = "cert-manager ClusterIssuer for Grafana's TLS certificate"
  type        = string
}

variable "keycloak_realm_url" {
  description = "URL of the Keycloak realm Grafana logs people in with, e.g. https://auth.coven.omelette.gay/auth/realms/omelette.gay"
  type        = string
  validation {
    condition     = startswith(var.keycloak_realm_url, "https://") && !endswith(var.keycloak_realm_url, "/")
    error_message = "keycloak_realm_url must start with https:// and have no trailing slash."
  }
}

variable "grafana_oauth_secret" {
  description = "Secret holding Grafana's Keycloak client, which the platform stack makes. Grafana reads client_secret from it, and starts without it. The platform stack uses the same name in monitoring.tf"
  type        = string
  default     = "grafana-keycloak-creds"
}

variable "discord_webhook_secret" {
  description = "Secret holding the Discord webhook URL (key webhook_url), which the platform stack makes where Discord alerts are on. Grafana reads it into DISCORD_WEBHOOK_URL, and starts without it. The platform stack uses the same name in monitoring.tf"
  type        = string
  default     = "discord-alerting-webhook"
}

variable "insecure_tls" {
  description = "Whether Grafana should skip checking Keycloak's certificate, and the blackbox exporter our sites' certificates, as on the testlab, where they come from Vault's CA"
  type        = bool
  default     = false
}

variable "smtp_host" {
  description = "SMTP relay Grafana and Alertmanager send mail through"
  type        = string
}

variable "smtp_port" {
  description = "Port of the SMTP relay"
  type        = number
}


variable "prometheus_memory_request" {
  description = "Memory Prometheus requests. The default is sized from coven; the testlab keeps far fewer metrics"
  type        = string
  default     = "3520Mi"
  nullable    = false
}

variable "grafana_memory_request" {
  description = "Memory Grafana requests. The default is sized from coven"
  type        = string
  default     = "736Mi"
  nullable    = false
}

variable "required_node_labels" {
  description = "Node labels Prometheus and Alertmanager must run on, e.g. { \"node-role.kubernetes.io/control-plane\" = \"true\" }, or none to run anywhere"
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "postgresql_preferred_zone" {
  description = "Zone Grafana's database's primary should normally be in (see the postgres-cluster module), or null for none"
  type        = string
  default     = null
}

variable "postgresql_restore_test_zone" {
  description = "Zone to test restoring Grafana's database's backups in (see the postgres-cluster module), or null for any untainted node"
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
  description = "Number of CNPG PostgreSQL instances for Grafana's database. Keep it at 2 or more on coven, as the cluster chart's alerts expect a standby. The single-node testlab can use 1"
  type        = number
  default     = 2
  validation {
    condition     = var.postgresql_instances >= 1 && floor(var.postgresql_instances) == var.postgresql_instances
    error_message = "postgresql_instances must be a whole number of at least 1."
  }
}

variable "backup_bucket" {
  description = "GCS bucket Grafana's database backs up to, or null for no backups (as on the testlab), which also leaves out the Longhorn, CNPG and k3s datastore backup alerts"
  type        = string
  default     = null
}

variable "backup_credentials_secret" {
  description = "Secret holding the GCP service account key the database backs up with, which the platform stack syncs from Vault under the same name (in monitoring.tf). Backups fail until it exists. Only used with a backup_bucket"
  type        = string
  default     = "grafana-gcp-backup-creds"
}

variable "restore_test_credentials_secret" {
  description = "Secret in the postgres-restore-test namespace holding a key that can only read the backups, which the platform stack's backup-credentials module makes under the same name (in monitoring.tf). Restore tests fail until it exists. Only used with a backup_bucket"
  type        = string
  default     = "grafana-gcp-restore-creds"
}

variable "cluster_domain" {
  description = "Domain the cluster's own services live under, e.g. coven.omelette.gay. Outbound mail is sent from it, and external-dns marks the records it manages with it"
  type        = string
  validation {
    condition     = can(regex("^([a-z0-9]([-a-z0-9]*[a-z0-9])?\\.)+[a-z]+$", var.cluster_domain))
    error_message = "cluster_domain must be a domain name, e.g. coven.omelette.gay."
  }
}

variable "cluster_issuer" {
  description = "cert-manager ClusterIssuer for the TLS certificates of the services installed here"
  type        = string
  validation {
    condition     = contains(["letsencrypt", "vault"], var.cluster_issuer)
    error_message = "cluster_issuer must be letsencrypt or vault."
  }
}

variable "keycloak_url" {
  description = "Keycloak base URL, including the base path, e.g. https://auth.coven.omelette.gay/auth"
  type        = string
  validation {
    condition     = startswith(var.keycloak_url, "https://") && !endswith(var.keycloak_url, "/")
    error_message = "keycloak_url must start with https:// and have no trailing slash."
  }
}

variable "keycloak_realm" {
  description = "Name of the Keycloak realm everyone logs in to apps with, which this stack makes. The bootstrap stack's keycloak_realm must match"
  type        = string
  default     = "omelette.gay"
}

variable "grafana_host" {
  description = "Hostname of Grafana, which the bootstrap stack installs"
  type        = string
}

variable "vault_host" {
  description = "Hostname of Vault, which the bootstrap stack installs"
  type        = string
}

variable "kubernetes_api_url" {
  description = "Address Vault uses to reach the Kubernetes API, to check service account tokens and to issue credentials"
  type        = string
  validation {
    condition     = startswith(var.kubernetes_api_url, "https://")
    error_message = "kubernetes_api_url must start with https://."
  }
}

variable "insecure_tls" {
  description = "Whether Vault should trust Keycloak's certificate on the testlab, where it comes from Vault's own CA rather than Let's Encrypt"
  type        = bool
  default     = false
}

variable "glitchtip_host" {
  description = "Hostname for GlitchTip"
  type        = string
}

variable "postgresql_preferred_zone" {
  description = "Zone the primary of GlitchTip's database should normally be in, or null for none"
  type        = string
  default     = null
}

variable "postgresql_restore_test_zone" {
  description = "Zone to test restoring the databases' backups in (see the postgres-cluster module), or null for any"
  type        = string
  default     = null
}

variable "volume_restore_test_zone" {
  description = "Zone to test restoring volumes' backups in (see the volume-restore-test module), or null for any"
  type        = string
  default     = null
}

variable "glitchtip_postgresql_instances" {
  description = "Number of CNPG PostgreSQL instances for GlitchTip"
  type        = number
  validation {
    condition     = var.glitchtip_postgresql_instances >= 1 && floor(var.glitchtip_postgresql_instances) == var.glitchtip_postgresql_instances
    error_message = "glitchtip_postgresql_instances must be a whole number, 1 or more."
  }
}

variable "glitchtip_sender_email" {
  description = "Email address GlitchTip sends emails from"
  type        = string
}

variable "glitchtip_keycloak_secret_revision" {
  description = "Increase this to rotate GlitchTip's Keycloak client secret (see the glitchtip module)"
  type        = number
  default     = 1
  validation {
    condition     = var.glitchtip_keycloak_secret_revision >= 1 && floor(var.glitchtip_keycloak_secret_revision) == var.glitchtip_keycloak_secret_revision
    error_message = "glitchtip_keycloak_secret_revision must be a whole number, 1 or more."
  }
}

variable "grafana_keycloak_secret_revision" {
  description = "Increase this to rotate Grafana's Keycloak client secret. Grafana is restarted to read the new one"
  type        = number
  default     = 1
  validation {
    condition     = var.grafana_keycloak_secret_revision >= 1 && floor(var.grafana_keycloak_secret_revision) == var.grafana_keycloak_secret_revision
    error_message = "grafana_keycloak_secret_revision must be a whole number, 1 or more."
  }
}

variable "vault_keycloak_secret_revision" {
  description = "Increase this to rotate the client secret Vault uses to log people in through Keycloak. Terraform writes it to Keycloak and Vault together"
  type        = number
  default     = 1
  validation {
    condition     = var.vault_keycloak_secret_revision >= 1 && floor(var.vault_keycloak_secret_revision) == var.vault_keycloak_secret_revision
    error_message = "vault_keycloak_secret_revision must be a whole number, 1 or more."
  }
}

variable "keycloak_automation_password_revision" {
  description = "Increase this to give Terraform's own Keycloak user a new password, written to Keycloak and Vault together"
  type        = number
  default     = 1
  validation {
    condition     = var.keycloak_automation_password_revision >= 1 && floor(var.keycloak_automation_password_revision) == var.keycloak_automation_password_revision
    error_message = "keycloak_automation_password_revision must be a whole number, 1 or more."
  }
}

variable "discord_alerts" {
  description = "Whether to send Grafana and Alertmanager alerts to Discord, using the webhook URL in Vault at gitops/grafana-discord-notifier"
  type        = bool
  default     = false
}

variable "loki_storage_size" {
  description = "Size of the volume Loki keeps its logs on"
  type        = string
  default     = "5Gi"
}

variable "loki_chunks_cache_memory" {
  description = "Memory for Loki's chunks cache, in MB. memcached requests all of it and fills it"
  type        = number
  default     = 1024
}

variable "dns_zone" {
  description = "Hetzner DNS zone containing cluster_domain, where external-dns manages records and outbound mail's DKIM, SPF and DMARC records are published. Null if there's no public DNS, as on the testlab"
  type = object({
    id   = string
    name = string
  })
  default = null
}

variable "mail_ipv4_addresses" {
  description = "Addresses outbound mail is sent from, for the SPF record"
  type        = list(string)
  default     = []
}

variable "outbound_mail_node_selector" {
  description = "Node labels outbound mail must run on, so it sends from an address in its SPF record"
  type        = map(string)
  default     = {}
}

variable "dkim_key_revision" {
  description = "Increase this to generate a new DKIM key for outbound mail. Mail may fail DKIM checks until postfix restarts with the new key"
  type        = number
  default     = 1
  validation {
    condition     = var.dkim_key_revision >= 1 && floor(var.dkim_key_revision) == var.dkim_key_revision
    error_message = "dkim_key_revision must be a whole number, 1 or more."
  }
}

variable "backup_bucket" {
  description = "GCS bucket Keycloak's database and Longhorn back up to, or null for no backups (as on the testlab). With none, the backup credentials aren't synced and there's no backup job"
  type        = string
  default     = null
}


variable "memory_requests" {
  description = "Memory requests for the workloads that use much less on the testlab than on coven. Any left out use the module's default, which is sized from coven"
  type = object({
    loki              = optional(string)
    loki_object_store = optional(string)
    alloy             = optional(string)
  })
  default = {}
}

variable "observability_node_labels" {
  description = "Node labels Prometheus, Alertmanager, Loki and Loki's object store must run on, or none to run anywhere. On coven, strix's side of the WireGuard link, so monitoring keeps working there when the link is down. The bootstrap stack's must match"
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "dead_mans_switch" {
  description = "Where to run this-is-fine, which posts to Discord when Alertmanager's Watchdog heartbeats stop, and the name it gives what it watches. Needs discord_alerts. Leave it null not to run it. On coven, grimhilde, the other side of the WireGuard link from Prometheus and Alertmanager"
  type = object({
    source_name = string
    node_labels = map(string)
  })
  default = null

  validation {
    condition     = var.dead_mans_switch == null || var.discord_alerts
    error_message = "dead_mans_switch posts to the Discord webhook, so it needs discord_alerts."
  }
}

variable "location_tolerations" {
  description = "Tolerations for the taints on nodes at a location (on coven, grimhilde's coven.omelette.gay/location=gs:NoSchedule), given to the workloads that can or must run there: per-node agents, stateless operators and the database instances (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

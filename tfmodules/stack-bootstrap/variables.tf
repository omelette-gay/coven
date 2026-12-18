variable "cluster_domain" {
  description = "Domain the cluster's own services live under, e.g. coven.omelette.gay. Mail is sent from it"
  type        = string
  validation {
    condition     = can(regex("^([a-z0-9]([-a-z0-9]*[a-z0-9])?\\.)+[a-z]+$", var.cluster_domain))
    error_message = "cluster_domain must be a domain name, e.g. coven.omelette.gay."
  }
}

variable "cluster_issuer" {
  description = "cert-manager ClusterIssuer for the TLS certificates of the services installed here (Grafana, Vault and Keycloak). On the testlab this is the Vault issuer, which platform creates, so these certificates are only issued once platform has been applied"
  type        = string
  validation {
    condition     = contains(["letsencrypt", "vault"], var.cluster_issuer)
    error_message = "cluster_issuer must be letsencrypt or vault."
  }
}

variable "letsencrypt_server" {
  description = "ACME server for the Let's Encrypt ClusterIssuer. Defaults to staging, so only production uses up real rate limits"
  type        = string
  default     = "https://acme-staging-v02.api.letsencrypt.org/directory"
  validation {
    condition     = startswith(var.letsencrypt_server, "https://")
    error_message = "letsencrypt_server must start with https://."
  }
}

variable "grafana_host" {
  description = "Hostname for Grafana"
  type        = string
}

variable "vault_host" {
  description = "Hostname for Vault"
  type        = string
}

variable "keycloak_url" {
  description = "Keycloak's base URL, including the path it's served under, e.g. https://auth.coven.omelette.gay/auth"
  type        = string
  validation {
    condition     = startswith(var.keycloak_url, "https://") && !endswith(var.keycloak_url, "/")
    error_message = "keycloak_url must start with https:// and have no trailing slash."
  }
}

variable "keycloak_realm" {
  description = "Keycloak realm Grafana logs people in with. The platform stack makes it, so this must match its keycloak_realm"
  type        = string
  default     = "omelette.gay"
}

variable "smtp_host" {
  description = "SMTP relay Grafana and Alertmanager send mail through. Defaults to the cluster's own relay, which the platform stack installs"
  type        = string
  default     = "mail.mail.svc.cluster.local"
}

variable "smtp_port" {
  description = "Port of the SMTP relay"
  type        = number
  default     = 587
}

variable "insecure_tls" {
  description = "Whether Grafana should skip checking Keycloak's certificate, as on the testlab, where it comes from Vault's CA"
  type        = bool
  default     = false
}

variable "host_aliases" {
  description = "Extra /etc/hosts entries for Grafana and Vault, so they can reach Keycloak on the testlab, where its hostname doesn't resolve in the cluster"
  type = list(object({
    ip        = string
    hostnames = list(string)
  }))
  default = []
}

variable "longhorn_over_provisioning_percentage" {
  description = "How much more storage Longhorn lets volumes ask for than is available, as a percentage"
  type        = number
  default     = 100
}

variable "longhorn_allow_degraded_volumes" {
  description = "Whether Longhorn can create volumes with fewer than the default 2 replicas. Needed on a single-node cluster such as the testlab"
  type        = bool
  default     = false
}

variable "keycloak_bootstrap_admin_password" {
  description = "Only set this on the first apply of a fresh cluster: see the keycloak module's bootstrap_admin_password"
  type        = string
  default     = null
  sensitive   = true
}

variable "keycloak_bootstrap_admin_username" {
  description = "Username of Keycloak's temporary first-boot admin, which the platform stack's root logs in as for its first apply"
  type        = string
}

variable "postgresql_preferred_zone" {
  description = "Zone the primaries of Keycloak's and Grafana's databases should normally be in, or null for none"
  type        = string
  default     = null
}

variable "keycloak_postgresql_instances" {
  description = "Number of CNPG PostgreSQL instances for Keycloak. The single-node testlab can use 1"
  type        = number
  default     = 2
  validation {
    condition     = var.keycloak_postgresql_instances >= 1 && floor(var.keycloak_postgresql_instances) == var.keycloak_postgresql_instances
    error_message = "keycloak_postgresql_instances must be a whole number of at least 1."
  }
}

variable "grafana_postgresql_instances" {
  description = "Number of CNPG PostgreSQL instances for Grafana. The single-node testlab can use 1"
  type        = number
  default     = 2
  validation {
    condition     = var.grafana_postgresql_instances >= 1 && floor(var.grafana_postgresql_instances) == var.grafana_postgresql_instances
    error_message = "grafana_postgresql_instances must be a whole number of at least 1."
  }
}

variable "backup_bucket" {
  description = "GCS bucket Keycloak's and Grafana's databases and Longhorn back up to, or null for no backups (as on the testlab)"
  type        = string
  default     = null
}


variable "memory_requests" {
  description = "Memory requests for the workloads that use much less on the testlab than on coven. Any left out use the module's default, which is sized from coven"
  type = object({
    prometheus = optional(string)
    grafana    = optional(string)
    vault      = optional(string)
    keycloak   = optional(string)
  })
  default = {}
}

variable "observability_node_labels" {
  description = "Node labels Prometheus, Alertmanager, Loki and Loki's object store must run on, or none to run anywhere. On coven, strix's side of the WireGuard link, so monitoring keeps working there when the link is down. The platform stack's must match"
  type        = map(string)
  default     = {}
  nullable    = false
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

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
  description = "Whether Grafana should skip checking Keycloak's certificate, as on the testlab, where it comes from Vault's CA"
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

variable "host_aliases" {
  description = "Extra /etc/hosts entries for Grafana, e.g. so it can reach Keycloak on the testlab"
  type = list(object({
    ip        = string
    hostnames = list(string)
  }))
  default = []
}

variable "controller_ips" {
  description = "Addresses of the controller nodes, where Prometheus scrapes the k3s components that don't run as pods"
  type        = list(string)
  validation {
    condition     = length(var.controller_ips) > 0 && alltrue([for ip in var.controller_ips : can(cidrhost("${ip}/32", 0)) || can(cidrhost("${ip}/128", 0))])
    error_message = "controller_ips must contain at least one IP address."
  }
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
  description = "Node labels Prometheus and Alertmanager must run on, e.g. { \"coven.omelette.gay/location\" = \"xdc\" }, or none to run anywhere. It's a requirement rather than a preference so they don't stay on another node after a drain"
  type        = map(string)
  default     = {}
  nullable    = false
}

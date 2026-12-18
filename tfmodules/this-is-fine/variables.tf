variable "namespace" {
  description = "The namespace to install this-is-fine in. Alertmanager's, so it can read the token's Secret"
  type        = string
}

variable "source_name" {
  description = "The name of what's being watched, used in the Discord messages, e.g. \"coven\""
  type        = string
}

variable "required_node_labels" {
  description = "Node labels this-is-fine must run on, e.g. { \"coven.omelette.gay/location\" = \"gs\" }. Keep it away from the nodes Prometheus and Alertmanager run on, so it keeps working when they don't"
  type        = map(string)
  nullable    = false
}

variable "discord_webhook_secret" {
  description = "The Secret in the namespace that holds the Discord webhook URL, as { name, key }"
  type = object({
    name = string
    key  = string
  })
}

variable "vault_kv_mountpoint" {
  description = "The Vault KV mount the webhook token is kept in"
  type        = string
}

variable "vault_kubernetes_auth_backend" {
  description = "The Vault Kubernetes auth backend External Secrets logs in with"
  type        = string
}

variable "tolerations" {
  description = "Tolerations for the taints on the node it runs on, away from Alertmanager (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

variable "namespace" {
  description = "Namespace to install Loki and Alloy into. It must already exist, and be the namespace Grafana runs in, as Loki's data source is found by Grafana's sidecar there"
  type        = string
  default     = "monitoring"
}

variable "storage_size" {
  description = "Size of the volume Loki keeps its logs on"
  type        = string
  default     = "5Gi"
  validation {
    condition     = can(regex("^[0-9]+(\\.[0-9]+)?(Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?$", var.storage_size))
    error_message = "storage_size must be a Kubernetes quantity, e.g. 5Gi."
  }
}

variable "chunks_cache_memory" {
  description = "Memory for Loki's chunks cache, in MB. memcached requests all of it and fills it"
  type        = number
  default     = 1024
  validation {
    condition     = var.chunks_cache_memory > 0 && floor(var.chunks_cache_memory) == var.chunks_cache_memory
    error_message = "chunks_cache_memory must be a whole number of MB."
  }
}

variable "vault_kv_mountpoint" {
  description = "Vault KV v2 mount for the object store's keys. Pass the mount's path from the stack that makes it"
  type        = string
  default     = "secret"
}

variable "vault_kubernetes_auth_backend" {
  description = "Path of Vault's Kubernetes auth method. Pass the auth backend's path from the stack that makes it"
  type        = string
  default     = "kubernetes"
}

variable "loki_memory_request" {
  description = "Memory Loki requests. The default is sized from coven; the testlab takes far fewer logs"
  type        = string
  default     = "992Mi"
  nullable    = false
}

variable "object_store_memory_request" {
  description = "Memory Loki's RustFS object store requests. The default is sized from coven"
  type        = string
  default     = "3328Mi"
  nullable    = false
}

variable "alloy_memory_request" {
  description = "Memory each node's Alloy requests. The default is sized from coven"
  type        = string
  default     = "864Mi"
  nullable    = false
}

variable "required_node_labels" {
  description = "Node labels Loki and its object store must run on, e.g. { \"coven.omelette.gay/location\" = \"xdc\" }, or none to run anywhere. It's a requirement rather than a preference so they don't stay on another node after a drain"
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "tolerations" {
  description = "Tolerations for the per-node agents (Alloy and Loki's canary), so they run on tainted nodes too (see ADR 013). Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

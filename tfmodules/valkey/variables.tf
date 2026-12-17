variable "namespace" {
  description = "Kubernetes namespace to install Valkey into: the namespace of the app that uses it. Also used for the Vault secret path and role"
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.namespace)) && length(var.namespace) <= 63
    error_message = "namespace must be a DNS label (lowercase letters, digits and hyphens, at most 63 characters)."
  }
}

variable "storage_size" {
  description = "Size of a Longhorn volume to keep Valkey's data on, so it survives restarts. If null, Valkey keeps everything in memory and loses it when the pod is replaced, which is fine for a cache. Changing it replaces the volume, losing the data. It isn't backed up"
  type        = string
  default     = null
  validation {
    condition     = var.storage_size == null || can(regex("^[0-9]+(\\.[0-9]+)?(Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?$", coalesce(var.storage_size, "0")))
    error_message = "storage_size must be a Kubernetes quantity, e.g. 1Gi, or null."
  }
}

variable "part_of" {
  description = "The app this belongs to, as its pods' app.kubernetes.io/part-of label (see docs/deploying-apps.md), or null for none"
  type        = string
  default     = null
}

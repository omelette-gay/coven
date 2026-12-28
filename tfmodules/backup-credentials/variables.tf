variable "backup_bucket" {
  description = "GCS bucket the service backs up to"
  type        = string
}

variable "service_name" {
  description = "Short name of the service being backed up. It names the service account (coven-backup-<service_name>) and the Vault secret (backups/<service_name>/...)"
  type        = string
  validation {
    condition     = can(regex("^[a-z][-a-z0-9]*[a-z0-9]$", var.service_name)) && length(var.service_name) <= 17
    error_message = "service_name must be lowercase letters, digits and hyphens, starting with a letter, and at most 17 characters so that the service account's ID is within Google's 30."
  }
}

variable "object_prefix" {
  description = "The folder in the bucket the service can use, ending in a slash (e.g. cnpg/keycloak/). It can't see or change anything outside it"
  type        = string
  validation {
    condition     = endswith(var.object_prefix, "/") && !startswith(var.object_prefix, "/") && !strcontains(var.object_prefix, "\"")
    error_message = "object_prefix must end in a slash, and must not start with one or contain a double quote."
  }
}

variable "credential_type" {
  description = "sa-key for a Google service account key (CNPG's Barman Cloud plugin, rclone), or hmac for S3-compatible credentials (Longhorn, MariaDB)"
  type        = string
  validation {
    condition     = contains(["sa-key", "hmac"], var.credential_type)
    error_message = "credential_type must be sa-key or hmac."
  }
}

variable "test_restore" {
  description = "Also make read-only credentials for object_prefix, for the postgres-restore-test module to test restoring the backups with"
  type        = bool
  default     = false
  validation {
    condition     = !var.test_restore || (var.credential_type == "sa-key" && length(var.service_name) <= 16)
    error_message = "test_restore needs sa-key credentials, and a service_name of at most 16 characters so that its service account's ID is within Google's 30."
  }
}

variable "vault_kv_mountpoint" {
  description = "Vault KV v2 mount to write the credentials to"
  type        = string
  default     = "secret"
}

variable "project_id" {
  description = "The GCP project the bucket and service account are in"
  type        = string
  default     = "coven-omelette-gay"
}

variable "k8s_namespace" {
  description = "Kubernetes namespace to sync the credentials into as a Secret, with External Secrets Operator. Leave it null where something else reads them from Vault, as Ansible does for k3s"
  type        = string
  default     = null
}

variable "k8s_secret_name" {
  description = "Name of the Secret. The service's Helm values, or its own repository, refer to it, so it's never renamed to a convention. Required with k8s_namespace"
  type        = string
  default     = null
  validation {
    condition     = (var.k8s_namespace == null) == (var.k8s_secret_name == null)
    error_message = "k8s_namespace and k8s_secret_name must be set together, or both left null."
  }
}

variable "vault_kubernetes_auth_backend" {
  description = "Path of Vault's Kubernetes auth method. Pass the auth backend's path from the stack that makes it, so the role is created after it. Only used with k8s_namespace"
  type        = string
  default     = "kubernetes"
}

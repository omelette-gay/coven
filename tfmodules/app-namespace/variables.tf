variable "name" {
  description = "Name of the namespace"
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.name)) && length(var.name) <= 63
    error_message = "name must be a DNS label (lowercase letters, digits and hyphens, at most 63 characters)."
  }
}

variable "allowed_hostnames" {
  description = "Every hostname the namespace is allowed to serve, including any this repo serves from it. This only permits them: the routes are made separately"
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for h in var.allowed_hostnames : can(regex("^([a-z0-9]([-a-z0-9]*[a-z0-9])?\\.)+[a-z0-9]([-a-z0-9]*[a-z0-9])?$", h))])
    error_message = "allowed_hostnames must be bare lowercase hostnames, without https://, wildcards or a trailing slash."
  }
}

variable "allowed_ports" {
  description = "Ports the namespace's LoadBalancer Services can use on the node, e.g. [\"25565/TCP\"]. Websites don't need any, as they go through Traefik. This only permits them: the firewall's list is in the inventory"
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for p in var.allowed_ports : can(regex("^[1-9][0-9]{0,4}/(TCP|UDP)$", p))])
    error_message = "allowed_ports must be a port and a protocol, e.g. 25565/TCP."
  }
}

variable "allowed_networks" {
  description = "Names of the extra networks the namespace's pods can use (see tfmodules/multus). This only permits them: make each with tfmodules/home-network-address"
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for n in var.allowed_networks : can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", n))])
    error_message = "allowed_networks must be names of networks in this namespace, without the namespace."
  }
}

variable "ghcr_secret_name" {
  description = "Name of a Secret to create in the namespace holding the GitHub Container Registry credentials, in the format imagePullSecrets expects. If null, the namespace can't pull private images"
  type        = string
  default     = null
  validation {
    condition     = var.ghcr_secret_name == null || (can(regex("^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$", var.ghcr_secret_name)) && length(var.ghcr_secret_name) <= 253)
    error_message = "ghcr_secret_name must be a valid Kubernetes Secret name (lowercase letters, digits, hyphens and dots, at most 253 characters)."
  }
}

variable "ghcr_vault_secret_name" {
  description = "Path of the KV v2 secret in Vault, relative to the mount, that holds the GHCR credentials (user and password)"
  type        = string
  default     = "repositories/ghcr"
}

variable "ghcr_policy_name" {
  description = "Vault policy that allows reading the GHCR credentials. Shared by every namespace, and created by the platform stack (tfmodules/stack-platform/vault.tf)"
  type        = string
  default     = "ghcr-creds-read"
}

variable "vault_kv_mountpoint" {
  description = "Vault KV v2 mount containing the GHCR credentials"
  type        = string
  default     = "secret"
}

variable "vault_server" {
  description = "Vault address reachable from the Kubernetes cluster"
  type        = string
  default     = "http://vault.vault.svc.cluster.local:8200"
}

variable "pod_security" {
  description = "Pod Security level for the namespace: `baseline` or `restricted`"
  type        = string
  default     = "baseline"
  validation {
    condition     = contains(["baseline", "restricted"], var.pod_security)
    error_message = "pod_security must be baseline or restricted."
  }
}

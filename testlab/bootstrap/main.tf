variable "keycloak_bootstrap_admin_password" {
  description = "Only set on the first apply of a fresh cluster, e.g. with TF_VAR_keycloak_bootstrap_admin_password (see docs/bootstrapping.md)"
  type        = string
  default     = null
  sensitive   = true
}

variable "keycloak_bootstrap_admin_username" {
  description = "Username of the temporary admin Keycloak creates on a fresh cluster's first apply. Platform's first apply logs in as it, so set the same value there (e.g. with TF_VAR_keycloak_bootstrap_admin_username)"
  type        = string
  default     = "temp-admin"
}

terraform {
  required_version = ">= 1.11.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.6"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.5"
    }
  }
}

provider "helm" {
  kubernetes = {
    config_path    = "~/.kube/config"
    config_context = "local"
  }
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = "local"
}

# Names the bootstrap and platform stacks share. Keep them the same as in ../platform/main.tf.
locals {
  cluster_domain = "coven.local"
  grafana_host   = "monitoring.${local.cluster_domain}"
  vault_host     = "vault.${local.cluster_domain}"

  keycloak_server    = "https://auth.${local.cluster_domain}"
  keycloak_base_path = "/auth"
  keycloak_url       = "${local.keycloak_server}${local.keycloak_base_path}"

  # the testlab doesn't back up
  backup_bucket = null
}

module "bootstrap" {
  source = "../../tfmodules/stack-bootstrap"

  cluster_domain = local.cluster_domain
  cluster_issuer = "vault"

  grafana_host                      = local.grafana_host
  vault_host                        = local.vault_host
  keycloak_url                      = local.keycloak_url
  backup_bucket                     = local.backup_bucket
  keycloak_bootstrap_admin_username = var.keycloak_bootstrap_admin_username
  keycloak_postgresql_instances     = 1
  grafana_postgresql_instances      = 1
  postgresql_preferred_zone         = "testlab"

  # The testlab has no taints, but tolerates coven's so that it runs the same settings (ADR 013)
  location_tolerations = [{ key = "coven.omelette.gay/location", value = "gs", effect = "NoSchedule" }]

  # Keycloak's certificate comes from Vault's CA, which Grafana doesn't trust
  insecure_tls = true
  # Keycloak's hostname doesn't resolve inside the testlab
  host_aliases = [{
    ip        = "192.168.57.100"
    hostnames = ["auth.coven.local"]
  }]
  longhorn_over_provisioning_percentage = 400

  # The testlab keeps far fewer metrics and secrets than coven, and has only 14 GB of memory. Sized from its own usage.
  memory_requests = {
    prometheus = "1152Mi"
    grafana    = "576Mi"
    vault      = "96Mi"
    keycloak   = "864Mi"
  }

  keycloak_bootstrap_admin_password = var.keycloak_bootstrap_admin_password
}

# Terraform takes over the StorageClass the Longhorn chart made, and replaces it, as its parameters can't change. PVs
# that use it aren't affected. Remove once applied
import {
  to = module.bootstrap.module.longhorn.kubernetes_storage_class_v1.longhorn
  id = "longhorn"
}

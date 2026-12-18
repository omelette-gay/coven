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

variable "project_id" {
  description = "The project ID"
  type        = string
  default     = "coven-omelette-gay"
}

terraform {
  required_version = ">= 1.11.0"

  backend "gcs" {
    bucket = "coven-tfstate"
    prefix = "terraform/bootstrap"
  }
  required_providers {
    external = {
      source  = "hashicorp/external"
      version = "~> 2.4"
    }
    google = {
      source  = "hashicorp/google"
      version = "~> 8.10"
    }
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "~> 1.70"
    }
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

provider "google" {
  project               = var.project_id
  region                = "europe-west2"
  user_project_override = true
  billing_project       = var.project_id
}

# bootstrap can't use Vault, as it runs before Vault is set up, so the token comes from the HCLOUD_TOKEN environment
# variable
provider "hcloud" {}

provider "helm" {
  kubernetes = {
    config_path = "~/.kube/config"
  }
}

provider "kubernetes" {
  config_path = "~/.kube/config"
}

# Names the bootstrap and platform stacks share. Keep them the same as in ../platform/main.tf.
locals {
  cluster_domain = "coven.omelette.gay"
  grafana_host   = "monitoring.${local.cluster_domain}"
  vault_host     = "vault.${local.cluster_domain}"

  keycloak_server    = "https://auth.${local.cluster_domain}"
  keycloak_base_path = "/auth"
  keycloak_url       = "${local.keycloak_server}${local.keycloak_base_path}"

  backup_bucket = "coven-backups"
}

module "bootstrap" {
  source = "../../tfmodules/stack-bootstrap"

  cluster_domain     = local.cluster_domain
  cluster_issuer     = "letsencrypt"
  letsencrypt_server = "https://acme-v02.api.letsencrypt.org/directory"

  grafana_host                      = local.grafana_host
  vault_host                        = local.vault_host
  keycloak_url                      = local.keycloak_url
  backup_bucket                     = local.backup_bucket
  keycloak_bootstrap_admin_username = var.keycloak_bootstrap_admin_username

  # Keep monitoring on the control plane, which it talks to constantly, and so on strix's side of the WireGuard link
  # when it breaks: the cluster is down without strix anyway (ADR 013). Keep this the same as in ../platform/main.tf.
  observability_node_labels = { "node-role.kubernetes.io/control-plane" = "true" }

  # Keycloak's and Grafana's databases serve from strix, with the apps using them (ADR 013)
  postgresql_preferred_zone = "xdc"

  # grimhilde's taint, which keeps everything that doesn't need the home network on strix (ADR 013). Keep this the
  # same as in ../platform/main.tf and ../apps/main.tf
  location_tolerations = [{ key = "coven.omelette.gay/location", value = "gs", effect = "NoSchedule" }]

  keycloak_bootstrap_admin_password = var.keycloak_bootstrap_admin_password
}

# Terraform takes over the StorageClass the Longhorn chart made, and replaces it, as its parameters can't change. PVs
# that use it aren't affected. Remove once applied
import {
  to = module.bootstrap.module.longhorn.kubernetes_storage_class_v1.longhorn
  id = "longhorn"
}

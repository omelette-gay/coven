variable "keycloak_bootstrap_admin_password" {
  description = "Only set on the first apply of a fresh cluster, e.g. with TF_VAR_keycloak_bootstrap_admin_password (see docs/bootstrapping.md)"
  type        = string
  default     = null
  sensitive   = true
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
  keycloak_realm     = "omelette.gay"
  # the temporary admin Keycloak creates on a fresh cluster, which platform's first apply logs in as
  keycloak_bootstrap_admin_username = "temp-admin"

  namespaces = {
    monitoring       = "monitoring"
    longhorn         = "longhorn-system"
    cert_manager     = "cert-manager"
    cnpg             = "cnpg-system"
    vault            = "vault"
    external_secrets = "external-secrets"
    keycloak         = "keycloak"
  }

  backup_bucket = "coven-backups"

  # The PostgreSQL image catalog, which the apps stack and self-deploying apps also reference by name
  postgresql_image_catalog = "postgresql"

  # Made by platform, used by bootstrap's services
  longhorn_backup_job_name           = "nightly-backup"
  longhorn_backup_credentials_secret = "gcp-backup-creds"
  keycloak_backup_credentials_secret = "keycloak-gcp-backup-creds"
  grafana_oauth_secret               = "grafana-keycloak-creds"
  discord_webhook_secret             = "discord-alerting-webhook"
}

module "bootstrap" {
  source = "../../tfmodules/stack-bootstrap"

  cluster_domain     = local.cluster_domain
  cluster_issuer     = "letsencrypt"
  letsencrypt_server = "https://acme-v02.api.letsencrypt.org/directory"

  namespaces                         = local.namespaces
  grafana_host                       = local.grafana_host
  vault_host                         = local.vault_host
  keycloak_url                       = local.keycloak_url
  keycloak_realm                     = local.keycloak_realm
  backup_bucket                      = local.backup_bucket
  longhorn_backup_job_name           = local.longhorn_backup_job_name
  postgresql_image_catalog           = local.postgresql_image_catalog
  longhorn_backup_credentials_secret = local.longhorn_backup_credentials_secret
  keycloak_backup_credentials_secret = local.keycloak_backup_credentials_secret
  grafana_oauth_secret               = local.grafana_oauth_secret
  discord_webhook_secret             = local.discord_webhook_secret
  keycloak_bootstrap_admin_username  = local.keycloak_bootstrap_admin_username

  # outbound mail, which the platform stack installs
  smtp_host = "mail.mail.svc.cluster.local"
  smtp_port = 587

  keycloak_bootstrap_admin_password = var.keycloak_bootstrap_admin_password
}

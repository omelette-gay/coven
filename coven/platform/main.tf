variable "keycloak_bootstrap_admin_password" {
  description = "Only set on platform's first apply on a fresh cluster, before Terraform's own Keycloak user exists: log in as Keycloak's temporary admin with this password instead of the credentials in Vault (see docs/bootstrapping.md). It's only used by the provider, so it isn't stored in state"
  type        = string
  default     = null
  sensitive   = true
}

variable "keycloak_bootstrap_admin_username" {
  description = "Username of the temporary admin Keycloak creates on a fresh cluster, which platform's first apply logs in as with keycloak_bootstrap_admin_password. Must match bootstrap's (e.g. set both with TF_VAR_keycloak_bootstrap_admin_username)"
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
    prefix = "terraform/platform"
  }
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.10"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.13"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.14.0"
    }
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "~> 1.70"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.5"
    }
    keycloak = {
      source  = "keycloak/keycloak"
      version = "~> 5.10"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.1"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.6"
    }
  }
}

provider "google" {
  project               = var.project_id
  region                = "europe-west2"
  user_project_override = true
  billing_project       = var.project_id
}

provider "vault" {
  address = "https://vault.coven.omelette.gay"
}

ephemeral "vault_kv_secret_v2" "hetzner" {
  mount = "secret"
  name  = "gitops/hetzner"
}

provider "hcloud" {
  token = ephemeral.vault_kv_secret_v2.hetzner.data["api_token"]
}

provider "helm" {
  kubernetes = {
    config_path = "~/.kube/config"
  }
}

provider "kubernetes" {
  config_path = "~/.kube/config"
}

ephemeral "vault_kv_secret_v2" "keycloak" {
  count = var.keycloak_bootstrap_admin_password == null ? 1 : 0

  mount = "secret"
  name  = "gitops/keycloak-master-credentials"
}

# Names the bootstrap and platform stacks share. Keep them the same as in ../bootstrap/main.tf.
locals {
  cluster_domain = "coven.omelette.gay"
  grafana_host   = "monitoring.${local.cluster_domain}"
  vault_host     = "vault.${local.cluster_domain}"

  keycloak_server    = "https://auth.${local.cluster_domain}"
  keycloak_base_path = "/auth"
  keycloak_url       = "${local.keycloak_server}${local.keycloak_base_path}"

  backup_bucket = "coven-backups"
}

provider "keycloak" {
  url       = local.keycloak_server
  base_path = local.keycloak_base_path
  realm     = "master"
  client_id = "admin-cli"
  username  = var.keycloak_bootstrap_admin_password == null ? ephemeral.vault_kv_secret_v2.keycloak[0].data["username"] : var.keycloak_bootstrap_admin_username
  password  = var.keycloak_bootstrap_admin_password == null ? ephemeral.vault_kv_secret_v2.keycloak[0].data["password"] : var.keycloak_bootstrap_admin_password
}

module "platform" {
  source = "../../tfmodules/stack-platform"

  keycloak_url  = local.keycloak_url
  grafana_host  = local.grafana_host
  vault_host    = local.vault_host
  backup_bucket = local.backup_bucket

  cluster_issuer = "letsencrypt"

  glitchtip_host                 = "errors.omelette.gay"
  glitchtip_postgresql_instances = 2
  postgresql_preferred_zone      = "xdc"
  # Backups are test restored on grimhilde, to keep the load off strix (ADR 013)
  postgresql_restore_test_zone = "gs"
  volume_restore_test_zone     = "gs"

  # grimhilde's taint (ADR 013). Keep this the same as in ../bootstrap/main.tf
  location_tolerations   = [{ key = "coven.omelette.gay/location", value = "gs", effect = "NoSchedule" }]
  glitchtip_sender_email = "glitchtip@coven.omelette.gay"

  # 2 rotates the Keycloak client secret and gives its Secret the standard keys (see tfmodules/keycloak-client)
  glitchtip_keycloak_secret_revision = 2

  # 2 replaces the client secret with one stored in Vault's KV store (see tfmodules/stack-platform/vault.tf)
  vault_keycloak_secret_revision = 2

  cluster_domain     = local.cluster_domain
  kubernetes_api_url = "https://strix.xdc.omelette.gay:6443"

  discord_alerts    = true
  loki_storage_size = "50Gi"

  # On grimhilde, so it notices when strix, Prometheus, Alertmanager or the WireGuard link stops, and can still post to
  # Discord over the home internet connection
  dead_mans_switch = {
    source_name = "coven"
    node_labels = { "coven.omelette.gay/location" = "gs" }
  }

  # Keep monitoring on the control plane, which it talks to constantly, and so on strix's side of the WireGuard link
  # when it breaks: the cluster is down without strix anyway (ADR 013). Keep this the same as in ../bootstrap/main.tf.
  observability_node_labels = { "node-role.kubernetes.io/control-plane" = "true" }

  dns_zone = {
    id   = data.hcloud_zone.omelette_gay.id
    name = data.hcloud_zone.omelette_gay.name
  }
  # strix, which outbound mail runs on
  mail_ipv4_addresses = ["168.119.4.112"]
  outbound_mail_node_selector = {
    "coven.omelette.gay/location" = "xdc"
  }
}

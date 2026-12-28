terraform {
  required_version = ">= 1.11.0"

  backend "gcs" {
    bucket = "coven-tfstate"
    prefix = "terraform/apps"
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
    time = {
      source  = "hashicorp/time"
      version = "~> 0.14.0"
    }
  }
}

provider "vault" {
  address = "https://vault.coven.omelette.gay"
}

ephemeral "vault_kv_secret_v2" "hetzner" {
  mount = "secret"
  name  = "gitops/hetzner"
}

# Apps that use Google APIs have their own GCP projects. Name the project on each resource; calls are billed to the
# coven project, as in the bootstrap stack, so they work even when an API isn't yet enabled in the app's project.
provider "google" {
  region                = "europe-west2"
  user_project_override = true
  billing_project       = "coven-omelette-gay"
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
  mount = "secret"
  name  = "gitops/keycloak-master-credentials"
}

provider "keycloak" {
  url       = local.keycloak_server
  base_path = local.keycloak_base_path
  realm     = "master"
  client_id = "admin-cli"
  username  = ephemeral.vault_kv_secret_v2.keycloak.data["username"]
  password  = ephemeral.vault_kv_secret_v2.keycloak.data["password"]
}

locals {
  keycloak_server    = "https://auth.coven.omelette.gay"
  keycloak_base_path = "/auth"
  keycloak_url       = "${local.keycloak_server}${local.keycloak_base_path}"
  keycloak_realm     = "omelette.gay"

  # The cert-manager ClusterIssuer for public hostnames, installed by the bootstrap stack
  cluster_issuer = "letsencrypt"

  # The cluster's workload identity pool provider, in the platform stack, for the gcp-workload-identity module
  coven_workload_identity_provider = "projects/211831137824/locations/global/workloadIdentityPools/coven/providers/coven-k3s"

  # The Longhorn recurring job that backs volumes up off-site
  longhorn_backup_job_name = "nightly-backup"

  # The GCS bucket CNPG databases back up to
  backup_bucket = "coven-backups"

  # The zone CNPG databases' primaries serve from, with the apps using them on strix (ADR 013)
  postgresql_preferred_zone = "xdc"

  # The zone their backups are test restored in: grimhilde, to keep the load off strix (ADR 013)
  postgresql_restore_test_zone = "gs"

  # grimhilde's taint (ADR 013), for the databases and Trivy's scan jobs. Keep this the same as in
  # ../bootstrap/main.tf
  location_tolerations = [{ key = "coven.omelette.gay/location", value = "gs", effect = "NoSchedule" }]

  # Outbound mail, installed by the platform stack
  smtp_host = "mail.mail.svc.cluster.local"
  smtp_port = 587

  # The blackbox exporter, installed by the bootstrap stack, which probes sites over HTTPS
  blackbox_prober = {
    url  = "blackbox-exporter-prometheus-blackbox-exporter.monitoring.svc.cluster.local:9115"
    path = "/probe"
  }

  # Run game servers next to the load balancer they're reached through, for speed (ADR 013). A requirement, as the
  # Factorio chart only takes a nodeSelector
  game_server_node = { "svccontroller.k3s.cattle.io/enablelb" = "true" }
}

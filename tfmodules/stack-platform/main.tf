terraform {
  required_version = ">= 1.11.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
    vault = {
      source  = "hashicorp/vault"
      version = ">= 5.10.1"
    }
    keycloak = {
      source  = "keycloak/keycloak"
      version = ">= 5.9.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.9.0"
    }
    http = {
      source  = "hashicorp/http"
      version = ">= 3.4.0"
    }
  }
}

locals {
  # Namespaces of the services the bootstrap stack installs: a copy of each module's namespace default, and of the
  # monitoring namespace bootstrap makes in its monitoring.tf
  namespaces = {
    monitoring   = "monitoring"
    longhorn     = "longhorn-system"
    cert_manager = "cert-manager"
    vault        = "vault"
    keycloak     = "keycloak"
  }

  # The Longhorn recurring job that backs volumes up off-site. The bootstrap stack labels volumes with this name.
  longhorn_backup_job_name = "nightly-backup"

  # the blackbox exporter bootstrap installs, which probes our sites from inside the cluster
  blackbox_prober = {
    url  = "blackbox-exporter-prometheus-blackbox-exporter.${local.namespaces.monitoring}.svc.cluster.local:9115"
    path = "/probe"
  }

  # Vault's address inside the cluster
  vault_internal_url = "http://vault.${local.namespaces.vault}.svc.cluster.local:8200"

  # Vault's mounts, so that everything using them is made after them on a fresh cluster
  vault = {
    kv_mountpoint           = vault_mount.secret.path
    kubernetes_auth_backend = vault_auth_backend.kubernetes.path
  }

  # grimhilde's taint, tolerated by what can or must run there: per-node agents, stateless operators and databases (ADR
  # 013). The testlab has no taints, but gets the same settings. Keep this the same as in ../stack-bootstrap and
  # coven/apps
  location_taint = { key = "coven.omelette.gay/location", value = "gs", effect = "NoSchedule" }
}

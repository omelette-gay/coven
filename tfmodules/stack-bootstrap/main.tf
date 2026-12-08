terraform {
  required_version = ">= 1.9.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.2.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# The services here are modules, ordered with depends_on where one needs another installed first. ADR 002 warns against
# depends_on on modules because it delays the module's data sources until apply, but none of these modules has any (the
# one data source this stack needs, the controller nodes, is in monitoring.tf), so it's safe here. Keep it that way.

locals {
  # Namespaces of the services installed here. The platform stack has a copy of the ones it needs (in its main.tf).
  namespaces = {
    monitoring       = "monitoring"
    longhorn         = "longhorn-system"
    cert_manager     = "cert-manager"
    cnpg             = "cnpg-system"
    vault            = "vault"
    external_secrets = "external-secrets"
    keycloak         = "keycloak"
  }

  # The ClusterImageCatalog every PostgreSQL cluster takes its image from (see ADR 009). The platform stack, the apps
  # stack and self-deploying apps reference it by this name.
  postgresql_image_catalog = "postgresql"

  # The Longhorn recurring job that backs volumes up off-site, which the platform stack creates under the same name
  longhorn_backup_job_name = "nightly-backup"

  # Longhorn volumes with these labels are backed up off-site by the recurring job the platform stack creates
  longhorn_backup_labels = {
    "recurring-job.longhorn.io/source"                            = "enabled"
    "recurring-job.longhorn.io/${local.longhorn_backup_job_name}" = "enabled"
  }
}

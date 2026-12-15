module "pling_org_uk_namespace" {
  source = "../../tfmodules/app-namespace"

  name             = "pling-org-uk"
  ghcr_secret_name = "ghcr-credentials"
}

module "pling_org_uk_www_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/www.pling.org.uk"
  role_name     = "www-pling-org-uk"
  k8s_namespace = module.pling_org_uk_namespace.name
}

module "whereisthenorthreally_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/whereisthenorthreally"
  role_name     = "whereisthenorthreally"
  k8s_namespace = module.pling_org_uk_namespace.name
}

module "what_if_proportional_representation_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/what-if-proportional-representation"
  role_name     = "what-if-proportional-representation"
  k8s_namespace = module.pling_org_uk_namespace.name
}

module "ubi_calculator_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/ubi-calculator"
  role_name     = "ubi-calculator"
  k8s_namespace = module.pling_org_uk_namespace.name
}

# The service name is shortened to fit in Google's 30 characters for a service account's ID
module "whereisthenorthreally_gcp_backup_credentials" {
  source = "../../tfmodules/backup-credentials"

  backup_bucket   = local.backup_bucket
  service_name    = "whereisthenorth"
  object_prefix   = "mariadb/whereisthenorthreally/"
  credential_type = "hmac"
  k8s_namespace   = module.pling_org_uk_namespace.name
  k8s_secret_name = "whereisthenorthreally-gcp-backups"
}

# The Secret used to be synced by a vault-k8s-secret module of its own
moved {
  from = module.whereisthenorthreally_gcp_backups_secret
  to   = module.whereisthenorthreally_gcp_backup_credentials.module.secret[0]
}

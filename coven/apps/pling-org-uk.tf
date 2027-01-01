module "pling_org_uk_namespace" {
  source = "../../tfmodules/namespace"

  name                 = "pling-org-uk"
  allowed_hostnames    = ["pling.org.uk", "www.pling.org.uk"]
  default_deny_ingress = false
}

module "pling_org_uk_ghcr_credentials" {
  source = "../../tfmodules/ghcr-credentials"

  namespace = module.pling_org_uk_namespace.name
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
  test_restore    = true
}

# The app's chart makes its database, so the names have to match the chart's
module "whereisthenorthreally_restore_test" {
  source = "../../tfmodules/mariadb-restore-test"

  name               = "whereisthenorthreally"
  live_namespace     = module.pling_org_uk_namespace.name
  live_mariadb_name  = "whereisthenorthreally-mariadb-cluster"
  backup_bucket      = local.backup_bucket
  backup_prefix      = "mariadb/whereisthenorthreally/"
  credentials_secret = module.whereisthenorthreally_gcp_backup_credentials.restore_test_secret_name
  schedule           = "0 2 * * 4"
  zone               = local.restore_test_zone
}

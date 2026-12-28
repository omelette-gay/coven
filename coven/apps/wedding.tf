module "wedding_namespace" {
  source = "../../tfmodules/app-namespace"

  name             = "wedding"
  ghcr_secret_name = "ghcr-credentials"
}

module "wedding_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "omelette-gay/wedding"
  role_name     = "wedding"
  k8s_namespace = module.wedding_namespace.name
}

module "wedding_app_secret" {
  source = "../../tfmodules/vault-k8s-secret"

  vault_secret_name        = "wedding/app"
  k8s_secret_name          = "wedding-app-secrets"
  k8s_namespace            = module.wedding_namespace.name
  k8s_service_account_name = "wedding-app-secrets"
  vault_role_name          = "wedding-app-secrets"
}

module "wedding_gcp_backup_credentials" {
  source = "../../tfmodules/backup-credentials"

  backup_bucket   = local.backup_bucket
  service_name    = "wedding"
  object_prefix   = "cnpg/wedding/"
  credential_type = "sa-key"
  k8s_namespace   = module.wedding_namespace.name
  k8s_secret_name = "wedding-gcp-backup-creds"
  test_restore    = true
}

# The app's chart makes its database, so this has to match the chart's settings
module "wedding_restore_test" {
  source = "../../tfmodules/postgres-restore-test"

  name               = "wedding"
  live_namespace     = module.wedding_namespace.name
  live_cluster_name  = "wedding-cluster"
  postgresql_major   = "18"
  backup_bucket      = local.backup_bucket
  backup_path        = "/cnpg/wedding/"
  backup_server_name = "wedding-cluster-pg18"
  credentials_secret = module.wedding_gcp_backup_credentials.restore_test_secret_name
  schedule           = "0 1 * * 0"
  storage_size       = "8Gi"
  zone               = local.postgresql_restore_test_zone
  tolerations        = local.location_tolerations
  # The database was created on an image with these locales, which the catalog's images don't have
  postgresql_parameters = {
    lc_messages = "C.UTF-8"
    lc_monetary = "C.UTF-8"
    lc_numeric  = "C.UTF-8"
    lc_time     = "C.UTF-8"
  }
}

module "wedding_sso" {
  source = "../../tfmodules/keycloak-client"

  keycloak_url        = local.keycloak_url
  keycloak_realm      = local.keycloak_realm
  client_id           = "wedding"
  client_name         = "Wedding"
  valid_redirect_uris = ["https://wedding.omelette.gay/oidc/callback/"]
  k8s_namespace       = module.wedding_namespace.name
  k8s_secret_name     = "wedding-sso-secrets"
}

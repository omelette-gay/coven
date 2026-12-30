module "home_assistant_namespace" {
  source = "../../tfmodules/app-namespace"

  name              = "home-assistant"
  allowed_hostnames = ["home.gs.omelette.gay"]
  ghcr_secret_name  = "ghcr-credentials"

  # Home Assistant and the Matter server need host networking for mDNS and multicast discovery
  pod_security = "host-network"
}

module "home_assistant_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "omelette-gay/home-assistant"
  role_name     = "home-assistant"
  k8s_namespace = module.home_assistant_namespace.name
}

module "home_assistant_sso" {
  source = "../../tfmodules/keycloak-client"

  keycloak_url        = local.keycloak_url
  keycloak_realm      = local.keycloak_realm
  client_id           = "home-assistant"
  client_name         = "Home Assistant"
  valid_redirect_uris = ["https://home.gs.omelette.gay/auth/oidc/callback"]
  client_roles        = ["admin", "resident"]
  k8s_namespace       = module.home_assistant_namespace.name
  k8s_secret_name     = "home-assistant-sso-secrets"
}

module "home_assistant_gcp_backup_credentials" {
  source = "../../tfmodules/backup-credentials"

  backup_bucket   = local.backup_bucket
  service_name    = "home-assistant"
  object_prefix   = "cnpg/home-assistant/"
  credential_type = "sa-key"
  k8s_namespace   = module.home_assistant_namespace.name
  k8s_secret_name = "home-assistant-gcp-backup-creds"
  test_restore    = true
}

# The app's chart makes and labels the volumes, so these have to match the chart's names
module "home_assistant_config_restore_test" {
  source = "../../tfmodules/volume-restore-test"

  claim_namespace = module.home_assistant_namespace.name
  claim_name      = "gs-home-assistant-config"
  schedule        = "0 5 23 * *"
  zone            = local.restore_test_zone
}

module "home_assistant_matter_restore_test" {
  source = "../../tfmodules/volume-restore-test"

  claim_namespace = module.home_assistant_namespace.name
  claim_name      = "data-gs-home-assistant-matter-server-0"
  schedule        = "0 5 25 * *"
  zone            = local.restore_test_zone
}

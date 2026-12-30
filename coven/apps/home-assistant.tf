module "home_assistant_namespace" {
  source = "../../tfmodules/app-namespace"

  name              = "home-assistant"
  allowed_hostnames = ["home.gs.omelette.gay"]
  allowed_networks  = [module.home_assistant_address.name, module.matter_server_address.name]
  ghcr_secret_name  = "ghcr-credentials"

  # Until the app moves both of its pods to their own addresses (#396)
  pod_security = "host-network"
}

# Home Assistant and the Matter server find devices with multicast and broadcast, so each has its own address on the
# home network. The app's chart attaches them to its pods by name
locals {
  home_network_interface = "enp4s0" # grimhilde's, where both run
}

module "home_assistant_address" {
  source = "../../tfmodules/home-network-address"

  name           = "home-assistant"
  namespace      = module.home_assistant_namespace.name
  node_interface = local.home_network_interface
  ipv4_address   = "192.168.178.21"
  mac_address    = "02:00:c0:a8:b2:c3"
}

module "matter_server_address" {
  source = "../../tfmodules/home-network-address"

  name           = "matter-server"
  namespace      = module.home_assistant_namespace.name
  node_interface = local.home_network_interface
  ipv4_address   = "192.168.178.22"
  mac_address    = "02:00:c0:a8:b2:c4"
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

module "home_assistant_namespace" {
  source = "../../tfmodules/namespace"

  name                 = "home-assistant"
  allowed_hostnames    = ["home.gs.omelette.gay"]
  allowed_networks     = [module.home_assistant_address.name, module.matter_server_address.name]
  default_deny_ingress = false
}

module "home_assistant_ghcr_credentials" {
  source = "../../tfmodules/ghcr-credentials"

  namespace = module.home_assistant_namespace.name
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
  allowed_inbound = [
    { protocol = "UDP", port = 5353 }, # mDNS
    { protocol = "UDP", port = 1900 }, # SSDP
    # Tuya Local listens on these for a few seconds every 10 minutes, to find devices that are new or have moved
    { protocol = "UDP", start_port = 6666, end_port = 6667 },
    { protocol = "UDP", port = 7000 },
    { protocol = "TCP", port = 18555 }, # go2rtc, for streaming cameras. We don't have any yet
    # Devices answer searches from their own address, so the answers don't count as replies. They go to whichever port the
    # search came from, which Linux picks from this range
    { protocol = "UDP", start_port = 32768, end_port = 60999 },
  ]
}

module "matter_server_address" {
  source = "../../tfmodules/home-network-address"

  name           = "matter-server"
  namespace      = module.home_assistant_namespace.name
  node_interface = local.home_network_interface
  ipv4_address   = "192.168.178.22"
  mac_address    = "02:00:c0:a8:b2:c4"
  allowed_inbound = [
    { protocol = "UDP", port = 5353 }, # mDNS
    # Matter's own traffic, on a port Linux picks from this range. Battery-powered devices can report hours apart, by when
    # the connection has been forgotten, so the report doesn't count as a reply
    # (https://github.com/matter-js/matterjs-server/blob/main/docs/os_requirements.md#stateful-firewalls-host-vm-hypervisor)
    { protocol = "UDP", start_port = 32768, end_port = 60999 },
  ]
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

# The app's chart makes its database, so this has to match the chart's settings
module "home_assistant_restore_test" {
  source = "../../tfmodules/postgres-restore-test"

  name               = "home-assistant"
  live_namespace     = module.home_assistant_namespace.name
  live_cluster_name  = "gs-home-assistant-cluster"
  postgresql_major   = "18"
  backup_bucket      = local.backup_bucket
  backup_path        = "/cnpg/home-assistant/"
  backup_server_name = "gs-home-assistant-cluster"
  credentials_secret = module.home_assistant_gcp_backup_credentials.restore_test_secret_name
  schedule           = "0 2 * * 0"
  storage_size       = "8Gi"
  zone               = local.restore_test_zone
  # The database was created on an image with these locales, which the catalog's images don't have
  postgresql_parameters = {
    lc_messages = "C.UTF-8"
    lc_monetary = "C.UTF-8"
    lc_numeric  = "C.UTF-8"
    lc_time     = "C.UTF-8"
  }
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

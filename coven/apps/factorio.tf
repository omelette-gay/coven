module "girlsclub_factorio" {
  source = "../../tfmodules/factorio"

  server_id = "girlsclub"
  port      = 21586
  dns = {
    hostname = "omelette.gay"
    zone     = data.hcloud_zone.omelette_gay
  }

  save_name          = "girls-club"
  server_name        = "Girls go Space"
  description        = "Just doing girls things, in space"
  password_protected = true

  required_node_labels        = local.game_server_node
  memory                      = "3.5Gi"
  disk_size                   = "2Gi"
  longhorn_recurring_job_name = local.longhorn_backup_job_name
}

module "chegsworld_factorio" {
  source = "../../tfmodules/factorio"

  server_id = "chegsworld"
  port      = 21587
  dns = {
    hostname = "chegsworld.omelette.gay"
    zone     = data.hcloud_zone.omelette_gay
  }

  save_name          = "chegsworld"
  server_name        = "Chegs World"
  description        = "Making a factory a home"
  password_protected = true

  required_node_labels        = local.game_server_node
  memory                      = "1.5Gi"
  longhorn_recurring_job_name = local.longhorn_backup_job_name
}

module "girlsclub_factorio_restore_test" {
  source = "../../tfmodules/volume-restore-test"

  claim_namespace = module.girlsclub_factorio.namespace
  claim_name      = "girlsclub-factorio-server-charts-datadir"
  schedule        = "0 5 13 * *"
  zone            = local.restore_test_zone
}

module "chegsworld_factorio_restore_test" {
  source = "../../tfmodules/volume-restore-test"

  claim_namespace = module.chegsworld_factorio.namespace
  claim_name      = "chegsworld-factorio-server-charts-datadir"
  schedule        = "0 5 15 * *"
  zone            = local.restore_test_zone
}

module "girlsclub_minecraft" {
  source = "../../tfmodules/minecraft"

  server_id = "girlsclub"
  port      = 21585
  dns = {
    hostname = "omelette.gay"
    zone     = data.hcloud_zone.omelette_gay
  }
  required_node_labels = local.game_server_node

  memory    = "4G"
  disk_size = "10Gi"

  backups_enabled             = true
  backup_disk_size            = "10Gi"
  longhorn_recurring_job_name = local.longhorn_backup_job_name

  motd = "Girls yearn for the mines"
  whitelist = [
    "DizzyUK83",
    "Laser2k13",
    "Katie_Armitage",
    "emilyg99",
    "Christinana_",
    "WiFiGirl92",
    "slimsadie12345",
    "avakf",
    "Mystic_Liv",
    "PaddyHasCake"
  ]
  ops = [
    "DizzyUK83",
    "Laser2k13"
  ]
}

module "girlsclub_minecraft_restore_test" {
  source = "../../tfmodules/volume-restore-test"

  claim_namespace = module.girlsclub_minecraft.namespace
  claim_name      = "girlsclub-minecraft-restic"
  schedule        = "0 5 17 * *"
  zone            = local.restore_test_zone
}

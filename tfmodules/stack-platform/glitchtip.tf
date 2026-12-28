module "glitchtip" {
  source = "../glitchtip"

  host                         = var.glitchtip_host
  cluster_issuer               = var.cluster_issuer
  keycloak_url                 = var.keycloak_url
  keycloak_secret_revision     = var.glitchtip_keycloak_secret_revision
  postgresql_instances         = var.glitchtip_postgresql_instances
  postgresql_preferred_zone    = var.postgresql_preferred_zone
  postgresql_restore_test_zone = var.postgresql_restore_test_zone
  postgresql_tolerations       = var.location_tolerations

  # backed up only where there's a backup bucket, like Keycloak
  backup_bucket               = var.backup_bucket
  longhorn_recurring_job_name = var.backup_bucket != null ? local.longhorn_backup_job_name : null
  sender_email                = var.glitchtip_sender_email
  keycloak_realm              = keycloak_realm.omelette_gay.realm
  smtp_host                   = module.outbound_mail.smtp_host
  smtp_port                   = module.outbound_mail.smtp_port
  blackbox_prober             = local.blackbox_prober

  vault_kv_mountpoint           = local.vault.kv_mountpoint
  vault_kubernetes_auth_backend = local.vault.kubernetes_auth_backend
}

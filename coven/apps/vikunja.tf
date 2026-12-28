# Task lists and kanban boards
module "vikunja" {
  source = "../../tfmodules/vikunja"

  host            = "tasks.omelette.gay"
  cluster_issuer  = local.cluster_issuer
  keycloak_url    = local.keycloak_url
  keycloak_realm  = local.keycloak_realm
  sender_email    = "vikunja@coven.omelette.gay"
  smtp_host       = local.smtp_host
  smtp_port       = local.smtp_port
  blackbox_prober = local.blackbox_prober

  # Must be set on first deploy: adding it later moves attachments to a new, empty volume
  longhorn_recurring_job_name  = local.longhorn_backup_job_name
  backup_bucket                = local.backup_bucket
  postgresql_preferred_zone    = local.postgresql_preferred_zone
  postgresql_restore_test_zone = local.postgresql_restore_test_zone
  postgresql_tolerations       = local.location_tolerations
}

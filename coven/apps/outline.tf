# A wiki for shared documents, with an MCP server for Claude
module "outline" {
  source = "../../tfmodules/outline"

  host            = "docs.omelette.gay"
  files_host      = "docs-files.omelette.gay"
  cluster_issuer  = local.cluster_issuer
  keycloak_url    = local.keycloak_url
  keycloak_realm  = local.keycloak_realm
  blackbox_prober = local.blackbox_prober

  # Must be set on first deploy: adding it later moves the attachments to a new, empty volume
  longhorn_recurring_job_name  = local.longhorn_backup_job_name
  backup_bucket                = local.backup_bucket
  postgresql_preferred_zone    = local.postgresql_preferred_zone
  postgresql_restore_test_zone = local.postgresql_restore_test_zone
  postgresql_tolerations       = local.location_tolerations
}

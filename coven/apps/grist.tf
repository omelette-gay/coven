# Spreadsheet-databases for structured shared data, with an MCP server for Claude
module "grist" {
  source = "../../tfmodules/grist"

  host            = "records.omelette.gay"
  cluster_issuer  = local.cluster_issuer
  keycloak_url    = "${local.keycloak_url}${local.keycloak_base_path}"
  keycloak_realm  = local.keycloak_realm
  admin_username  = "chris"
  blackbox_prober = local.blackbox_prober

  # Must be set on first deploy: adding it later moves the documents to a new, empty volume
  longhorn_recurring_job_name = local.nightly_backup_job
  postgresql_image_catalog    = local.postgresql_image_catalog
  backup_bucket               = local.backup_bucket
}

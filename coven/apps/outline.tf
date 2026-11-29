# A wiki for shared documents, with an MCP server for Claude
module "outline" {
  source = "../../tfmodules/outline"

  host            = "docs.omelette.gay"
  files_host      = "docs-files.omelette.gay"
  cluster_issuer  = local.cluster_issuer
  keycloak_url    = "${local.keycloak_url}${local.keycloak_base_path}"
  keycloak_realm  = local.keycloak_realm
  blackbox_prober = local.blackbox_prober

  # Must be set on first deploy: adding it later moves the attachments to a new, empty volume
  longhorn_recurring_job_name = local.nightly_backup_job
  postgresql_image_catalog    = local.postgresql_image_catalog
  backup_bucket               = local.backup_bucket
}

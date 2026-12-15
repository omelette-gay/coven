# The credentials the k3s datastore snapshots on strix are uploaded with, which Ansible reads from Vault (see
# coven/inventory/group_vars/k3s_controllers). Every other service's are made alongside the service itself.
module "k3s_backup_credentials" {
  source = "../../tfmodules/backup-credentials"

  backup_bucket       = local.backup_bucket
  service_name        = "k3s"
  object_prefix       = "k3s/"
  credential_type     = "sa-key"
  vault_kv_mountpoint = module.platform.vault_kv_mountpoint
  project_id          = var.project_id
}

# Longhorn is installed by bootstrap. Its backups go to GCS with an HMAC key that only works in its backupstore/ folder,
# which is written to Vault.
module "longhorn_backup_gcp_credentials" {
  source = "../backup-credentials"
  count  = var.backup_bucket != null ? 1 : 0

  backup_bucket                 = var.backup_bucket
  service_name                  = "longhorn"
  object_prefix                 = "backupstore/"
  credential_type               = "hmac"
  vault_kv_mountpoint           = local.vault.kv_mountpoint
  vault_kubernetes_auth_backend = local.vault.kubernetes_auth_backend
  k8s_namespace                 = local.namespaces.longhorn
  # Longhorn reads this Secret by name: see backup_credentials_secret in the longhorn module
  k8s_secret_name = "gcp-backup-creds"
}

# Backs up volumes labelled for it off-site, such as Vault's (labelled by the bootstrap stack)
resource "kubernetes_manifest" "longhorn_backup_job" {
  count = var.backup_bucket != null ? 1 : 0

  manifest = {
    apiVersion = "longhorn.io/v1beta2"
    kind       = "RecurringJob"
    metadata = {
      name      = local.longhorn_backup_job_name
      namespace = local.namespaces.longhorn
    }
    spec = {
      cron        = "30 7,19 * * *"
      task        = "backup"
      retain      = 14
      concurrency = 2
    }
  }
}

# Restores the newest backup of Vault's volume into a scratch one every week, to check that it works
module "volume_restore_test" {
  source = "../volume-restore-test"
  count  = var.backup_bucket != null ? 1 : 0

  longhorn_namespace = local.namespaces.longhorn
  vault_namespace    = local.namespaces.vault
  # After the night's PostgreSQL restore test, which starts at 01:00, and before Longhorn's backups at 07:30
  vault_schedule = "0 5 * * 1"
  zone           = var.volume_restore_test_zone
  tolerations    = var.location_tolerations
}

# Trims the filesystems of volumes that aren't backed up, so space their apps free goes back to the node. Longhorn puts
# a volume in the default group when it has no other recurring job. Backed-up volumes are left out: the snapshot each
# backup leaves holds their data, and a trim can't reclaim space from it.
resource "kubernetes_manifest" "longhorn_trim_job" {
  manifest = {
    apiVersion = "longhorn.io/v1beta2"
    kind       = "RecurringJob"
    metadata = {
      name      = "weekly-trim"
      namespace = local.namespaces.longhorn
    }
    spec = {
      cron        = "0 3 * * 0"
      task        = "filesystem-trim"
      groups      = ["default"]
      retain      = 0
      concurrency = 2
    }
  }
}

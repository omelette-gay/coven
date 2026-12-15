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

# The Secret used to be synced by a vault-k8s-secret module of its own
moved {
  from = module.longhorn_backup_credentials[0]
  to   = module.longhorn_backup_gcp_credentials[0].module.secret[0]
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

# Replica rebuilds (e.g. after a node reboot) copy everything written since the volume's last snapshot, so volumes that
# are never snapshotted get copied in full over the WireGuard tunnel. The "default" group applies this job to every
# volume that has no recurring job of its own; volumes labelled for the backup job above already get a snapshot with
# each backup. Only a couple are kept, as on volumes with a lot of churn (e.g. RustFS for Loki) each snapshot holds on
# to data that has since been deleted.
resource "kubernetes_manifest" "longhorn_snapshot_job" {
  manifest = {
    apiVersion = "longhorn.io/v1beta2"
    kind       = "RecurringJob"
    metadata = {
      name      = "daily-snapshot"
      namespace = local.namespaces.longhorn
    }
    spec = {
      cron        = "0 3 * * *"
      task        = "snapshot"
      groups      = ["default"]
      retain      = 2
      concurrency = 2
    }
  }
}

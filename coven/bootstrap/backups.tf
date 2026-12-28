resource "google_storage_bucket" "backup_bucket" {
  name          = "coven-backups"
  location      = "EUROPE-WEST2"
  force_destroy = false

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # Each service can delete its own backups, so this is what protects them from a compromised or misconfigured service.
  # See "Recovering deleted backups" in docs/backups-and-recovery.md
  soft_delete_policy {
    retention_duration_seconds = 14 * 24 * 60 * 60
  }

  # k3s datastore snapshots are taken every few hours by the omelette.k3s-backup Ansible role, which doesn't clean up
  # after itself, so expire them here. matches_prefix only matches from the start of the object name, so this can't
  # touch the cnpg/, mariadb/ or Longhorn backups, which manage their own retention.
  lifecycle_rule {
    condition {
      age            = 14
      matches_prefix = ["k3s/"]
    }
    action {
      type = "Delete"
    }
  }

  # CNPG only expires backups in the archive a database is writing to, so this cleans up the ones left behind by major
  # upgrades, restores and removed apps. Live databases keep 30 days, so it should never reach their backups.
  # Never do this to Longhorn's backupstore/: its backups share blocks, so new ones still need old objects.
  lifecycle_rule {
    condition {
      age            = 90
      matches_prefix = ["cnpg/"]
    }
    action {
      type = "Delete"
    }
  }
}

# Each service gets its own service account, limited to its own folder in the bucket, from the backup-credentials module
# where the service is set up. They each need this role as well, as clients check the bucket exists before using it, and
# no predefined role gives that without letting them read or list every object.
resource "google_project_iam_custom_role" "backup_bucket_metadata" {
  role_id     = "backupBucketMetadata"
  title       = "Backup bucket metadata"
  description = "Read a bucket's metadata, but none of its objects"
  permissions = ["storage.buckets.get"]
}

# roles/editor can't change a bucket's IAM, so this lets CI's apply add and remove each service's bindings on this bucket
# and nothing else, without an owner having to apply every new service. It can't touch objects directly, but it could
# grant itself access to them, so CI is trusted with the backups' contents (see ADR 006). The role and this binding are
# applied by a project owner from their own machine, like githubactions.tf.
resource "google_project_iam_custom_role" "backup_bucket_iam_editor" {
  role_id     = "backupBucketIamEditor"
  title       = "Backup bucket IAM editor"
  description = "Read and change a bucket's IAM policy, but nothing else"
  permissions = ["storage.buckets.getIamPolicy", "storage.buckets.setIamPolicy"]
}

resource "google_storage_bucket_iam_member" "ci_backup_iam_editor" {
  bucket = google_storage_bucket.backup_bucket.name
  role   = google_project_iam_custom_role.backup_bucket_iam_editor.id
  member = local.coven_ci_principals["tfapply-stack coven"]
}

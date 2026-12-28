terraform {
  required_version = ">= 1.9.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.10.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
    time = {
      source  = "hashicorp/time"
      version = ">= 0.14.0"
    }
    vault = {
      source  = "hashicorp/vault"
      version = ">= 5.10.1"
    }
  }
}

locals {
  use_hmac = var.credential_type == "hmac"

  # Object requests are matched on the object's name, but a list request's name is the bucket's, so those are matched on
  # the prefix they ask for. A list that doesn't ask for a prefix inside ours is refused.
  object_condition = "resource.name.startsWith(\"projects/_/buckets/${var.backup_bucket}/objects/${var.object_prefix}\") || api.getAttribute(\"storage.googleapis.com/objectListPrefix\", \"\").startsWith(\"${var.object_prefix}\")"

  # Taken from the resource that writes it, so the Secret is only synced once it's there
  vault_secret_name = coalesce(one(vault_kv_secret_v2.hmac[*].name), one(vault_kv_secret_v2.service_account_key[*].name))

  # Made by the bootstrap stack, in coven/bootstrap/backups.tf
  bucket_metadata_role = "projects/${var.project_id}/roles/backupBucketMetadata"
}

resource "google_service_account" "this" {
  project     = var.project_id
  account_id  = "coven-backup-${var.service_name}"
  description = var.read_only ? "Reads the backups in ${var.object_prefix} in ${var.backup_bucket} for ${var.service_name}" : "Backs up ${var.service_name} to ${var.object_prefix} in ${var.backup_bucket}"
}

resource "google_storage_bucket_iam_member" "objects" {
  bucket = var.backup_bucket
  role   = var.read_only ? "roles/storage.objectViewer" : "roles/storage.objectAdmin"
  member = google_service_account.this.member

  condition {
    title       = "only ${var.object_prefix}"
    description = "Limits ${var.service_name}'s backups to its own folder"
    expression  = local.object_condition
  }
}

# Clients check that the bucket exists before they use it, which is all the service account can do outside its own folder.
# S3-style clients (Longhorn, MariaDB) also send listings the folder's condition can't predict, such as a prefix with no
# trailing slash, so they get legacyBucketReader instead. That lists the names of every object in the bucket, but still
# can't read, change or delete any outside the folder.
resource "google_storage_bucket_iam_member" "bucket_metadata" {
  bucket = var.backup_bucket
  role   = local.use_hmac ? "roles/storage.legacyBucketReader" : local.bucket_metadata_role
  member = google_service_account.this.member
}

# rotate keys every 30 days
resource "time_rotating" "key_rotation" {
  rotation_days = 30
}

# you can't trigger a replace by rotation automatically, so this works around it https://github.com/hashicorp/terraform-provider-time/issues/118
resource "time_static" "key_rotation" {
  rfc3339 = time_rotating.key_rotation.rfc3339
}

# HMAC credentials, which are compatible with AWS's formats (which Longhorn and MariaDB need)
resource "google_storage_hmac_key" "this" {
  count = local.use_hmac ? 1 : 0

  project               = var.project_id
  service_account_email = google_service_account.this.email

  lifecycle {
    replace_triggered_by = [time_static.key_rotation]
  }
}

resource "vault_kv_secret_v2" "hmac" {
  count = local.use_hmac ? 1 : 0

  mount = var.vault_kv_mountpoint
  name  = "backups/${var.service_name}/service-account-creds"

  data_json = jsonencode(
    {
      AWS_ACCESS_KEY_ID     = google_storage_hmac_key.this[0].access_id
      AWS_ENDPOINTS         = "https://storage.googleapis.com"
      AWS_SECRET_ACCESS_KEY = google_storage_hmac_key.this[0].secret
    }
  )
}

# A Google service account key, which CNPG's Barman Cloud plugin and rclone use
resource "google_service_account_key" "this" {
  count = local.use_hmac ? 0 : 1

  service_account_id = google_service_account.this.name

  keepers = {
    rotation_time = time_rotating.key_rotation.rotation_rfc3339
  }
}

resource "vault_kv_secret_v2" "service_account_key" {
  count = local.use_hmac ? 0 : 1

  mount = var.vault_kv_mountpoint
  name  = "backups/${var.service_name}/service-account-key"

  data_json = jsonencode(
    {
      "APPLICATION_CREDENTIALS" = base64decode(google_service_account_key.this[0].private_key)
    }
  )
}

# The credentials as a Secret in the service's namespace. Its ServiceAccount and Vault role are named after the service
module "secret" {
  source = "../vault-k8s-secret"
  count  = var.k8s_namespace != null ? 1 : 0

  vault_secret_name             = local.vault_secret_name
  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
  k8s_secret_name               = var.k8s_secret_name
  k8s_namespace                 = var.k8s_namespace
  k8s_service_account_name      = "${var.service_name}-gcp-backup-creds"
  vault_role_name               = "${var.service_name}-gcp-backup-creds"
}

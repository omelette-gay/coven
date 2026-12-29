# A second service account for testing that the backups can be restored (see the postgres-restore-test and
# mariadb-restore-test modules), which can read them but not change or delete them. It's separate from the main one,
# rather than both being made with for_each, so that adding or removing it never touches the key the backups use.

locals {
  # Made by the cnpg and mariadb-operator modules
  restore_test_namespace = local.use_hmac ? "mariadb-restore-test" : "postgres-restore-test"

  # Taken from the resource that writes it, so the Secret is only synced once it's there
  restore_test_vault_secret_name = one(concat(vault_kv_secret_v2.restore_test_hmac[*].name, vault_kv_secret_v2.restore_test[*].name))

  # Keycloak's and Grafana's are also defaults in their modules, as those are in an earlier stack
  restore_test_secret_name = "${var.service_name}-gcp-restore-creds"
}

resource "google_service_account" "restore_test" {
  count = var.test_restore ? 1 : 0

  project     = var.project_id
  account_id  = "coven-restore-${var.service_name}"
  description = "Tests restoring ${var.service_name}'s backups from ${var.object_prefix} in ${var.backup_bucket}"
}

resource "google_storage_bucket_iam_member" "restore_test_objects" {
  count = var.test_restore ? 1 : 0

  bucket = var.backup_bucket
  role   = "roles/storage.objectViewer"
  member = google_service_account.restore_test[0].member

  condition {
    title       = "only ${var.object_prefix}"
    description = "Limits ${var.service_name}'s restore tests to its own folder"
    expression  = local.object_condition
  }
}

resource "google_storage_bucket_iam_member" "restore_test_bucket_metadata" {
  count = var.test_restore ? 1 : 0

  bucket = var.backup_bucket
  role   = local.bucket_metadata_role
  member = google_service_account.restore_test[0].member
}

resource "google_storage_hmac_key" "restore_test" {
  count = var.test_restore && local.use_hmac ? 1 : 0

  project               = var.project_id
  service_account_email = google_service_account.restore_test[0].email

  lifecycle {
    replace_triggered_by = [time_static.key_rotation]
  }
}

resource "vault_kv_secret_v2" "restore_test_hmac" {
  count = var.test_restore && local.use_hmac ? 1 : 0

  mount = var.vault_kv_mountpoint
  name  = "backups/${var.service_name}/restore-test-service-account-creds"

  data_json = jsonencode(
    {
      AWS_ACCESS_KEY_ID     = google_storage_hmac_key.restore_test[0].access_id
      AWS_SECRET_ACCESS_KEY = google_storage_hmac_key.restore_test[0].secret
    }
  )
}

resource "google_service_account_key" "restore_test" {
  count = var.test_restore && !local.use_hmac ? 1 : 0

  service_account_id = google_service_account.restore_test[0].name

  keepers = {
    rotation_time = time_rotating.key_rotation.rotation_rfc3339
  }
}

resource "vault_kv_secret_v2" "restore_test" {
  count = var.test_restore && !local.use_hmac ? 1 : 0

  mount = var.vault_kv_mountpoint
  name  = "backups/${var.service_name}/restore-test-service-account-key"

  data_json = jsonencode(
    {
      "APPLICATION_CREDENTIALS" = base64decode(google_service_account_key.restore_test[0].private_key)
    }
  )
}

module "restore_test_secret" {
  source = "../vault-k8s-secret"
  count  = var.test_restore ? 1 : 0

  vault_secret_name             = local.restore_test_vault_secret_name
  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
  k8s_secret_name               = local.restore_test_secret_name
  k8s_namespace                 = local.restore_test_namespace
  k8s_service_account_name      = local.restore_test_secret_name
  vault_role_name               = local.restore_test_secret_name
}

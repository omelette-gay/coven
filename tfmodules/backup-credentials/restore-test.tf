# A second service account for testing that the backups can be restored (see the postgres-restore-test module), which
# can read them but not change or delete them. It's separate from the main one, rather than both being made with
# for_each, so that adding or removing it never touches the key the backups use.

locals {
  # Made by the cnpg module
  restore_test_namespace = "postgres-restore-test"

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

resource "google_service_account_key" "restore_test" {
  count = var.test_restore ? 1 : 0

  service_account_id = google_service_account.restore_test[0].name

  keepers = {
    rotation_time = time_rotating.key_rotation.rotation_rfc3339
  }
}

resource "vault_kv_secret_v2" "restore_test" {
  count = var.test_restore ? 1 : 0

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

  vault_secret_name             = vault_kv_secret_v2.restore_test[0].name
  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
  k8s_secret_name               = local.restore_test_secret_name
  k8s_namespace                 = local.restore_test_namespace
  k8s_service_account_name      = local.restore_test_secret_name
  vault_role_name               = local.restore_test_secret_name
}

output "service_account_email" {
  description = "The service account the credentials are for"
  value       = google_service_account.this.email
}

output "k8s_secret_name" {
  description = "Name of the Secret the credentials are synced into, or null without a k8s_namespace"
  value       = var.k8s_secret_name
}

output "restore_test_secret_name" {
  description = "Name of the Secret the restore test's credentials are synced into, or null without test_restore"
  value       = var.test_restore ? local.restore_test_secret_name : null
}

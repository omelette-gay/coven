module "vault" {
  source = "../vault"

  host                = var.vault_host
  memory_request      = var.memory_requests.vault
  cluster_issuer      = var.cluster_issuer
  data_storage_labels = local.longhorn_backup_labels

  depends_on = [
    helm_release.prometheus_operator_crds,
    module.longhorn,
    module.cert_manager,
    kubernetes_manifest.redirect_https,
  ]
}

module "vault_restore_test" {
  source = "../volume-restore-test"
  count  = var.backup_bucket != null ? 1 : 0

  claim_namespace = "vault"
  claim_name      = "data-vault-0"
  schedule        = "0 5 11 * *"
  zone            = var.restore_test_zone

  depends_on = [module.longhorn, module.vault]
}

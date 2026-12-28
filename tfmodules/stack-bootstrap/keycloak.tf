module "keycloak" {
  source = "../keycloak"

  url                          = var.keycloak_url
  memory_request               = var.memory_requests.keycloak
  cluster_issuer               = var.cluster_issuer
  backup_bucket                = var.backup_bucket
  postgresql_instances         = var.keycloak_postgresql_instances
  postgresql_preferred_zone    = var.postgresql_preferred_zone
  postgresql_restore_test_zone = var.postgresql_restore_test_zone
  postgresql_tolerations       = var.location_tolerations
  bootstrap_admin_username     = var.keycloak_bootstrap_admin_username
  bootstrap_admin_password     = var.keycloak_bootstrap_admin_password

  # Longhorn first, so the database's volumes get its storage class
  depends_on = [
    helm_release.prometheus_operator_crds,
    module.longhorn,
    module.cnpg,
    module.cert_manager,
    kubernetes_manifest.redirect_https,
  ]
}

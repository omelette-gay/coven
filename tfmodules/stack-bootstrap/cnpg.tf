module "cnpg" {
  source = "../cnpg"

  namespace          = local.namespaces.cnpg
  image_catalog_name = local.postgresql_image_catalog

  # the barman-cloud plugin's webhook certificate comes from cert-manager
  depends_on = [helm_release.prometheus_operator_crds, module.cert_manager]
}

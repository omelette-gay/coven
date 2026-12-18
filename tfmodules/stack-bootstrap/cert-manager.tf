module "cert_manager" {
  source = "../cert-manager"

  tolerations = var.location_tolerations

  acme_email         = "acme@${var.cluster_domain}"
  letsencrypt_server = var.letsencrypt_server

  depends_on = [helm_release.prometheus_operator_crds]
}

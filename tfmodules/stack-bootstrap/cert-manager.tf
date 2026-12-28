module "cert_manager" {
  source = "../cert-manager"

  tolerations = [local.location_taint]

  acme_email         = "acme@${var.cluster_domain}"
  letsencrypt_server = var.letsencrypt_server

  depends_on = [helm_release.prometheus_operator_crds]
}

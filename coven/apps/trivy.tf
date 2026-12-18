module "trivy" {
  source = "../../tfmodules/trivy"

  tolerations = local.location_tolerations
}

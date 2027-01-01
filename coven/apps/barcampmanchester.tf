module "barcampmanchester_namespace" {
  source = "../../tfmodules/namespace"

  name                 = "barcampmanchester"
  allowed_hostnames    = ["barcampmanchester.co.uk", "www.barcampmanchester.co.uk"]
  default_deny_ingress = false
  default_deny_egress  = true
}

module "barcampmanchester_ghcr_credentials" {
  source = "../../tfmodules/ghcr-credentials"

  namespace = module.barcampmanchester_namespace.name
}

module "barcampmanchester_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/barcampmanchester.co.uk"
  role_name     = "barcampmanchester"
  k8s_namespace = module.barcampmanchester_namespace.name
}

module "wedding_namespace" {
  source = "../../tfmodules/namespace"

  name                 = "wedding"
  allowed_hostnames    = ["wedding.omelette.gay"]
  default_deny_ingress = false
  default_deny_egress  = true
}

module "wedding_ghcr_credentials" {
  source = "../../tfmodules/ghcr-credentials"

  namespace = module.wedding_namespace.name
}

module "wedding_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "omelette-gay/wedding"
  role_name     = "wedding"
  k8s_namespace = module.wedding_namespace.name
}

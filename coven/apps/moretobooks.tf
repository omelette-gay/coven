module "moretobooks_namespace" {
  source = "../../tfmodules/namespace"

  name                 = "moretobooks"
  allowed_hostnames    = ["moretobooks.com", "www.moretobooks.com"]
  default_deny_ingress = false
  default_deny_egress  = true
}

module "moretobooks_ghcr_credentials" {
  source = "../../tfmodules/ghcr-credentials"

  namespace = module.moretobooks_namespace.name
}

module "moretobooks_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/moretobooks"
  role_name     = "moretobooks"
  k8s_namespace = module.moretobooks_namespace.name
}

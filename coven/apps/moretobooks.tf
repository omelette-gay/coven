module "moretobooks_namespace" {
  source = "../../tfmodules/app-namespace"

  name              = "moretobooks"
  allowed_hostnames = ["moretobooks.com", "www.moretobooks.com"]
  ghcr_secret_name  = "ghcr-credentials"
}

module "moretobooks_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/moretobooks"
  role_name     = "moretobooks"
  k8s_namespace = module.moretobooks_namespace.name
}

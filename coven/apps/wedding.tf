module "wedding_namespace" {
  source = "../../tfmodules/app-namespace"

  name              = "wedding"
  allowed_hostnames = ["wedding.omelette.gay"]
  ghcr_secret_name  = "ghcr-credentials"
}

module "wedding_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "omelette-gay/wedding"
  role_name     = "wedding"
  k8s_namespace = module.wedding_namespace.name
}

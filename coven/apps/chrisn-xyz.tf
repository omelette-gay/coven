module "chrisn_xyz_namespace" {
  source = "../../tfmodules/app-namespace"

  name = "chrisn-xyz"
}

module "chrisn_xyz_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "cnorthwood/chrisn.xyz"
  role_name     = "chrisn-xyz"
  k8s_namespace = module.chrisn_xyz_namespace.name
}

module "chrisn_xyz_wordpress_secret" {
  source = "../../tfmodules/vault-k8s-secret"

  vault_secret_name        = "chrisn-xyz/wordpress"
  k8s_secret_name          = "wordpress"
  k8s_namespace            = module.chrisn_xyz_namespace.name
  k8s_service_account_name = "chrisn-xyz-wordpress-secrets"
  vault_role_name          = "chrisn-xyz-wordpress-secrets"
}

module "chrisn_xyz_gcp_backups_secret" {
  source = "../../tfmodules/vault-k8s-secret"

  vault_secret_name        = "backups/service-account-creds"
  k8s_secret_name          = "gcp-backups"
  k8s_namespace            = module.chrisn_xyz_namespace.name
  k8s_service_account_name = "chrisn-xyz-gcp-backups"
  vault_role_name          = "chrisn-xyz-gcp-backups"
}

# Media uploads, in S3 rather than on a volume mounted into WordPress, so more than one pod can run at once and deploys
# can roll without downtime. The S3 Uploads plugin writes from inside the cluster, and the site links to the files on
# media.chrisn.xyz, where anyone can fetch them but not list the bucket. The plugin keeps WordPress's uploads/ folder in
# each key, so the `app` bucket gives the same paths as on the site (https://media.chrisn.xyz/app/uploads/...).
# `uploads` was the first bucket, and goes once the site has moved to `app`
module "chrisn_xyz_object_store" {
  source = "../../tfmodules/object-store"

  name                        = "chrisn-xyz"
  namespace                   = module.chrisn_xyz_namespace.name
  buckets                     = ["app", "uploads"]
  longhorn_recurring_job_name = local.nightly_backup_job

  public_api = {
    host                = "media.chrisn.xyz"
    cluster_issuer      = "letsencrypt"
    buckets             = ["app", "uploads"]
    public_read_buckets = ["app", "uploads"]
  }
}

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

module "chrisn_xyz_gcp_backup_credentials" {
  source = "../../tfmodules/backup-credentials"

  backup_bucket   = local.backup_bucket
  service_name    = "chrisn-xyz"
  object_prefix   = "mariadb/chrisn-xyz/"
  credential_type = "hmac"
  k8s_namespace   = module.chrisn_xyz_namespace.name
  k8s_secret_name = "gcp-backups"
}

# The Secret used to be synced by a vault-k8s-secret module of its own
moved {
  from = module.chrisn_xyz_gcp_backups_secret
  to   = module.chrisn_xyz_gcp_backup_credentials.module.secret[0]
}

# Media uploads, in S3 rather than on a volume mounted into WordPress, so more than one pod can run at once and deploys
# can roll without downtime. The S3 Uploads plugin writes from inside the cluster, and the site links to the files on
# media.chrisn.xyz, where anyone can fetch them but not list the bucket. The plugin keeps WordPress's uploads/ folder in
# each key, so the `app` bucket gives the same paths as on the site (https://media.chrisn.xyz/app/uploads/...)
module "chrisn_xyz_object_store" {
  source = "../../tfmodules/object-store"

  name                        = "chrisn-xyz"
  namespace                   = module.chrisn_xyz_namespace.name
  buckets                     = ["app"]
  memory_request              = "160Mi"
  longhorn_recurring_job_name = local.longhorn_backup_job_name

  public_api = {
    host                = "media.chrisn.xyz"
    cluster_issuer      = local.cluster_issuer
    buckets             = ["app"]
    public_read_buckets = ["app"]
  }
}

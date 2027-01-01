module "chrisn_xyz_namespace" {
  source = "../../tfmodules/namespace"

  name                 = "chrisn-xyz"
  allowed_hostnames    = ["chrisn.xyz", "media.chrisn.xyz"]
  default_deny_ingress = false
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
  test_restore    = true
}

# The app's chart makes its database, so the names have to match the chart's
module "chrisn_xyz_restore_test" {
  source = "../../tfmodules/mariadb-restore-test"

  name               = "chrisn-xyz"
  live_namespace     = module.chrisn_xyz_namespace.name
  live_mariadb_name  = "chrisn-xyz-mariadb-cluster"
  backup_bucket      = local.backup_bucket
  backup_prefix      = "mariadb/chrisn-xyz/"
  credentials_secret = module.chrisn_xyz_gcp_backup_credentials.restore_test_secret_name
  schedule           = "0 2 * * 2"
  zone               = local.restore_test_zone
}

# Media uploads, in S3 rather than on a volume mounted into WordPress, so more than one pod can run at once and deploys
# can roll without downtime. The S3 Uploads plugin writes from inside the cluster, and the site links to the files on
# media.chrisn.xyz, where anyone can fetch them but not list the bucket. The plugin keeps WordPress's uploads/ folder in
# each key, so the `app` bucket gives the same paths as on the site (https://media.chrisn.xyz/app/uploads/...)
module "chrisn_xyz_object_store" {
  source = "../../tfmodules/object-store"

  name                        = "chrisn-xyz"
  namespace                   = module.chrisn_xyz_namespace.name
  part_of                     = module.chrisn_xyz_namespace.name
  buckets                     = ["app"]
  memory_request              = "160Mi"
  longhorn_recurring_job_name = local.longhorn_backup_job_name

  restore_test = {
    schedule = "0 5 7 * *"
    zone     = local.restore_test_zone
  }

  public_api = {
    host                = "media.chrisn.xyz"
    cluster_issuer      = local.cluster_issuer
    buckets             = ["app"]
    public_read_buckets = ["app"]
  }
}

# Backup credentials

Gives one service its own credentials for backing up to a GCS bucket, limited to one folder in it, so that a service
that is compromised or misconfigured can't read, change or delete another's backups.

It makes:

- A service account, `coven-backup-<service_name>`.
- A binding of `roles/storage.objectAdmin` on the bucket, with an IAM condition that limits it to `object_prefix`. This
  covers listing as well as reading, writing and deleting, but a list has to ask for a prefix inside the folder.
- A bucket-level binding, because clients check the bucket exists first. For `sa-key` credentials it's the
  `backupBucketMetadata` role, which only has `storage.buckets.get` (the bootstrap stack makes it, in
  `coven/bootstrap/backups.tf`, so it has to have been applied). For `hmac` credentials it's
  `roles/storage.legacyBucketReader`, as S3-style clients (Longhorn, MariaDB) list with prefixes the folder's condition
  can't predict, such as one with no trailing slash, and are refused otherwise. That lets them list the names of every
  object in the bucket, but not read, change or delete any outside their folder.
- A key for the service account, replaced every 30 days: either a service account key (`credential_type = "sa-key"`) or
  an HMAC key (`"hmac"`), written to Vault at `backups/<service_name>/service-account-key` or
  `backups/<service_name>/service-account-creds`.
- With a `k8s_namespace`, the Secret that holds them there, named `k8s_secret_name`, using the
  [vault-k8s-secret](../vault-k8s-secret/README.md) module. Its ServiceAccount and Vault role are named
  `<service_name>-gcp-backup-creds`. Leave both out where something else reads the credentials from Vault (k3s's, which
  Ansible reads).
- With `test_restore`, for a database, a second service account, `coven-restore-<service_name>`, which can only read the
  folder (`roles/storage.objectViewer`). Its key is the same type as the main one's. It's in Vault at
  `backups/<service_name>/restore-test-service-account-key` (or `-creds`), and in a Secret in the namespace the database's
  restore test runs in: `postgres-restore-test` for `sa-key`, where the
  [postgres-restore-test](../postgres-restore-test/README.md) module uses it, or `mariadb-restore-test` for `hmac`, for the
  [mariadb-restore-test](../mariadb-restore-test/README.md) module.

```hcl
module "backup_credentials" {
  source = "../backup-credentials"

  backup_bucket   = var.backup_bucket
  service_name    = "keycloak"
  object_prefix   = "cnpg/keycloak/"
  credential_type = "sa-key"
  k8s_namespace   = "keycloak"
  k8s_secret_name = "keycloak-gcp-backup-creds"
  test_restore    = true
}
```

Use `count` to leave it out where there's no bucket (the testlab).

The secret's name is whatever the service's Helm values, or its own repository, already refer to, so it isn't
standardised. The service name can be at most 17 characters, as Google limits service account IDs to 30, or 16
with `test_restore`.

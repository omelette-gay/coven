# PostgreSQL cluster

A CloudNativePG database for one app, installed with the
[`cluster` chart](https://github.com/cloudnative-pg/charts/tree/main/charts/cluster) in the app's namespace. Every
Terraform-managed app with a Postgres database uses it (Keycloak, Grafana, GlitchTip, Grist, Outline and Vikunja). The
self-deploying apps (wedding, Home Assistant) install the chart from their own repos, so changes here need making there
too.

It sets what every database here has in common:

- **The image** comes from the shared ClusterImageCatalog (see
  [ADR 009](../../docs/adr/009-take-postgres-images-from-a-shared-image-catalog.md)), so only the major version is set.
  Changing `postgresql_major` upgrades the database in place: read "Major upgrades" in
  [backups and recovery](../../docs/backups-and-recovery.md) first.
- **Alerts**: the chart's rules, apart from `CNPGClusterHighReplicationLag` (a duplicate of
  `CNPGClusterPhysicalReplicationLagWarning`), the logical replication rules (we have no subscriptions) and, with fewer
  than 3 instances, `CNPGClusterHAWarning`, which would never stop firing.
- **Backups**, with `backup` set: base backups and WAL go to GCS through the Barman Cloud plugin, base backups on
  `schedule` (every database here backs up twice a day). Each major archives under its own `serverName`
  (`<name>-cluster-pg<major>`), as a new major's WAL would overwrite the old one's. The credentials come from the app,
  usually from the [backup-credentials](../backup-credentials/README.md) module. Stagger `schedule` from the other
  databases'.

```hcl
module "db" {
  source = "../postgres-cluster"

  namespace        = local.namespace
  database         = "outline"
  postgresql_major = "18"
  instances        = var.postgresql_instances
  image_catalog    = var.postgresql_image_catalog
  memory_request   = "160Mi"
  storage_size     = var.postgresql_storage_size

  backup = var.backup_bucket == null ? null : {
    bucket             = var.backup_bucket
    path               = "/cnpg/${local.namespace}/"
    credentials_secret = module.backup_gcp_credentials[0].k8s_secret_name
    schedule           = "0 30 10,22 * * *"
  }
}
```

The app connects to `host` with the credentials in the `app_secret_name` Secret (`username`, `password`, `uri` and
more), and can pin itself near the primary with the `cnpg.io/cluster` label (`cluster_name`).

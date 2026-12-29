# PostgreSQL cluster

A CloudNativePG database for one app, installed with the
[`cluster` chart](https://github.com/cloudnative-pg/charts/tree/main/charts/cluster) in the app's namespace. Every
Terraform-managed app with a Postgres database uses it (Keycloak, Grafana, GlitchTip, Grist, Outline and Vikunja). The
self-deploying apps (wedding, Home Assistant) install the chart from their own repos, so changes here need making there
too.

It sets what every database here has in common:

- **The image** comes from the shared ClusterImageCatalog, `postgresql`, which the [cnpg](../cnpg/README.md) module
  makes (see [ADR 009](../../docs/adr/009-take-postgres-images-from-a-shared-image-catalog.md)), so only the major
  version is set.
  Changing `postgresql_major` upgrades the database in place: read "Major upgrades" in
  [backups and recovery](../../docs/backups-and-recovery.md) first.
- **Alerts**: the chart's rules, apart from `CNPGClusterHighReplicationLag` (a duplicate of
  `CNPGClusterPhysicalReplicationLagWarning`), the logical replication rules (we have no subscriptions) and, with fewer
  than 3 instances, `CNPGClusterHAWarning` (and with one, `CNPGClusterHACritical`), which would never stop firing.
- **Backups**, with a `backup_bucket`: WAL goes to `backup_path` in it (`/cnpg/<namespace>/` by default) through the
  Barman Cloud plugin, and base backups on `backup_schedule` (every database here backs up twice a day: stagger it from
  the others'). Each major archives under its own `serverName` (`<name>-cluster-pg<major>`), as a new major's WAL would
  overwrite the old one's. The credentials Secret comes from the app, usually from the
  [backup-credentials](../backup-credentials/README.md) module, which needs Vault, so the bootstrap stack's databases
  get theirs from the platform stack.
- **Restore tests**, whenever there are backups: the newest one is restored into a scratch cluster every week, on
  `restore_test_schedule`, to check that it works (see the [postgres-restore-test](../postgres-restore-test/README.md)
  module). It has read-only credentials of its own, which [backup-credentials](../backup-credentials/README.md) makes
  with `test_restore = true`.
- **A preferred zone**, `preferred_zone`, set as the `coven.omelette.gay/preferred-zone` label on the Cluster: the
  zone its primary should normally be in. The [cnpg](../cnpg/README.md) module's job switches it back there, and an
  alert fires when it stays elsewhere (see
  [ADR 013](../../docs/adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)).
- **One instance on each node**: the instances' anti-affinity is `required` on `kubernetes.io/hostname`, so two never
  share a node, and an instance with nowhere to go waits. `tolerations` lets them run on tainted nodes.

```hcl
module "db" {
  source = "../postgres-cluster"

  namespace        = local.namespace
  database         = "outline"
  postgresql_major = "18"
  instances        = var.postgresql_instances
  preferred_zone   = var.postgresql_preferred_zone
  memory_request   = "160Mi"
  storage_size     = var.postgresql_storage_size

  backup_bucket                   = var.backup_bucket
  backup_credentials_secret       = one(module.backup_gcp_credentials[*].k8s_secret_name)
  backup_schedule                 = "0 30 10,22 * * *"
  restore_test_credentials_secret = one(module.backup_gcp_credentials[*].restore_test_secret_name)
  restore_test_schedule           = "0 1 * * 3"
  restore_test_zone               = var.postgresql_restore_test_zone
}
```

The app connects to `host` with the credentials in the `app_secret_name` Secret (`username`, `password`, `uri` and
more), and can pin itself near the primary with the `cnpg.io/cluster` label (`cluster_name`).

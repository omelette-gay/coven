# CloudNativePG

Installs the [CloudNativePG](https://cloudnative-pg.io/) operator, which runs every PostgreSQL cluster (each app
installs its own with the `cluster` chart, through the [postgres-cluster](../postgres-cluster/README.md) module for the
Terraform-managed apps), and the barman-cloud plugin, which backs them up to GCS (see
[backups and recovery](../../docs/backups-and-recovery.md)). Called by the bootstrap stack. The plugin's webhook
certificate comes from cert-manager, so cert-manager must be installed first.

## Switching primaries back to their preferred zone

A database can say which zone its primary should normally be in with the `coven.omelette.gay/preferred-zone` label (see
[ADR 013](../../docs/adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)). CNPG can't do this itself,
so the `switch-to-preferred-zone` CronJob checks every five minutes and asks CNPG for a switchover, as
`kubectl cnpg promote` does, when a primary is elsewhere. It only does so when the cluster is healthy with every
instance ready, to a ready instance in the preferred zone on a node that isn't cordoned. The script is
`files/switch-to-preferred-zone.py`; run it with `DRY_RUN=true` to see what it would do. `tolerations` lets the
operator, the plugin and this job run on tainted nodes.

## Restore tests

The `postgres-restore-test` namespace is where the tests that PostgreSQL backups can be restored run. This module makes
what they share: the namespace, their permissions, and the network policy that keeps everything else away from the
restored data. Each database's test comes from the [postgres-restore-test](../postgres-restore-test/README.md) module.

## Image catalog

The module also makes the ClusterImageCatalog every PostgreSQL cluster takes its image from (see
[ADR 009](../../docs/adr/009-take-postgres-images-from-a-shared-image-catalog.md)), `postgresql`. The
[postgres-cluster](../postgres-cluster/README.md) module and the self-deploying apps' charts refer to it by that name.
It's upstream's `catalog-minimal-trixie.yaml` from [cloudnative-pg/artifacts](https://github.com/cloudnative-pg/artifacts),
fetched at the commit pinned in `main.tf`, which Renovate updates weekly. Planning fetches it from GitHub.

When a catalog image changes, the operator rolls every cluster on that major: standbys first, then a switchover. It waits
`clusters_rollout_delay` seconds between clusters and `instances_rollout_delay` between instances, so they don't all
restart at once.

# Longhorn

Installs [Longhorn](https://longhorn.io/), our default storage class. Called by the bootstrap stack.

The iSCSI packages Longhorn needs on each node are installed by the `omelette.storage` Ansible role. With `backup_bucket`
set, backups go to that GCS bucket, with credentials and a recurring backup job that the platform stack makes, as they
need Vault and Longhorn's CRDs (see [backups and recovery](../../docs/backups-and-recovery.md)). The testlab sets no
bucket, so its volumes have no backups or scheduled snapshots.

k3s's own local-path storage class is disabled in the Ansible inventory (`disable: [local-storage]`), so Longhorn's is
the only one.

## The UI

Longhorn's UI has no login, so a network policy refuses connections from other pods. Reach it with
`kubectl port-forward` (see [diagnosing issues](../../docs/diagnosing-issues.md#port-forwards)).

## Tolerations

`tolerations` lets Longhorn run on tainted nodes (see
[ADR 013](../../docs/adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)). The chart's components (the
managers, UI and driver deployer) get them on the next apply. The components Longhorn runs itself (the CSI driver,
engine images and instance managers) get them through the `taint-toleration` setting, which Longhorn only applies
while no volume is attached: until then the setting shows `applied: false`, and Longhorn applies it within a minute of
the last volume detaching. Changing the tolerations on coven means a window with every workload that has a volume
stopped.

## Restore tests

The `volume-restore-test` namespace is where the tests that volumes' backups can be restored run. This module makes it,
with a network policy that cuts off the pods using the restored data. Each volume's test comes from the
[volume-restore-test](../volume-restore-test/README.md) module.

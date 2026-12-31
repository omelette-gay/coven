# PostgreSQL restore test

Checks every week that a PostgreSQL database's backup can be restored. The
[postgres-cluster](../postgres-cluster/README.md) module sets it up for every database with backups. A self-deploying
app's database is installed from its own repo, so it needs its own call to this module here, like the one in
[home-assistant.tf](../../coven/apps/home-assistant.tf). When that repo upgrades Postgres to a new major,
change the call's `postgresql_major` and `backup_server_name` too.

The test is a CronJob in the `postgres-restore-test` namespace, which:

1. Restores the newest backup into a new one-instance CNPG cluster, with the same major version (`restore.py`).
2. Checks that it's as recent as the live database's archive, and reads all of it with `pg_dumpall` (`check.sh`).
3. Deletes the cluster.

`PostgresRestoreTestOverdue`, in the [kube-prometheus-stack](../kube-prometheus-stack/README.md) module, fires if a test
hasn't succeeded in 8 days.

It's a small local chart, `charts/postgres-restore-test`, so that the bootstrap stack can use it on a new cluster,
before CNPG's CRDs are there (see [ADR 002](../../docs/adr/002-three-stack-terraform-for-cluster-configuration.md)).
The module passes in a hash of its files, so an edit is deployed without changing the chart's version.

## Credentials

The test reads the backups with a service account key of its own, which can only read that database's folder, and can't
change or delete anything. The [backup-credentials](../backup-credentials/README.md) module makes it alongside the
database's own, with `test_restore = true`, and outputs the Secret's name to pass in as `credentials_secret`.

The keys share a namespace, and the tests can create CNPG clusters in it, which can use any Secret there. So something
that took over one test could read every database's backups, but not change them or reach the live databases'
credentials.

The bootstrap stack's databases get theirs from the platform stack, as making one needs Vault, so their tests fail
until platform has been applied.

## How it checks the data is recent

Before restoring, the test asks Prometheus for the newest WAL segment the live database has archived. The restore has to
get past the start of that segment. This works the same for every database, however rarely its app writes anything, and
needs no access to the live one. It doesn't cover WAL that hasn't been archived yet, which is normally the last few
minutes: `LastFailedArchiveTime` fires if archiving breaks.

## Keeping the backups and the restored data safe

- The tests have a namespace of their own because they can delete any CNPG cluster in it. The [cnpg](../cnpg/README.md)
  module makes it, with their permissions and network policy.
- The Barman Cloud plugin is only used for recovery. It must never be in the restored cluster's own `plugins`, or that
  cluster would archive its WAL to the bucket.
- Only the tests and the CNPG operator can connect to a restored database, and no app is ever started against one.
- The restored cluster belongs to the test's Job, which is deleted a day after it finishes. So if every attempt fails,
  the cluster is there to look at for a day, then goes too. A test that hangs is stopped after 4 hours, so that
  it's deleted in the same way.

## Running one by hand

```shell
kubectl create job -n postgres-restore-test --from=cronjob/<name> <name>-manual
kubectl logs -n postgres-restore-test -f job/<name>-manual -c restore
kubectl logs -n postgres-restore-test -f job/<name>-manual -c check
```

To restore to a point in time instead, set `TARGET_TIME`. This skips the check that the data is recent. Taking the Job's
owner off stops it counting as the weekly test:

```shell
kubectl create job -n postgres-restore-test --from=cronjob/<name> <name>-pitr --dry-run=client -o json |
  jq --arg time '<e.g. 2026-08-13T04:00:00Z>' 'del(.metadata.ownerReferences) |
    .spec.template.spec.initContainers[0].env += [{name: "TARGET_TIME", value: $time}]' |
  kubectl create -f -
```

The database must have written something after the target time, or Postgres stops with "recovery ended before configured
recovery target was reached". For a database that's quiet, choose a time just before its last write.

To restore a different archive in the database's folder, such as the copy a real restore makes, set `SERVER_NAME` to its
name in the same way. `SKIP_RECENT_CHECK` skips the check that the data is recent, for when the live database is down.

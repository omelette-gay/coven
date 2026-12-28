# PostgreSQL restore tests

Checks that PostgreSQL backups can be restored, by restoring each database's newest one every week. Each database has a
CronJob in the `restore-test` namespace, which:

1. Restores the backup into a new one-instance CNPG cluster, with the same major version (`files/restore.py`).
2. Checks that it's as recent as the live database's archive, and reads all of it with `pg_dumpall` (`files/check.sh`).
3. Deletes the cluster.

`PostgresRestoreTestOverdue`, in the [kube-prometheus-stack](../kube-prometheus-stack/README.md) module, fires if a test
hasn't succeeded in 8 days.

```hcl
module "postgres_restore_tests" {
  source = "../../tfmodules/postgres-restore-test"

  backup_bucket = local.backup_bucket

  databases = {
    vikunja = {
      namespace        = "vikunja"
      cluster          = "db-cluster"
      postgresql_major = "18"
      schedule         = "0 1 * * 1"
      storage_size     = "5Gi"
    }
  }
}
```

The archive is expected to be named `<cluster>-pg<major>`, as the [postgres-cluster](../postgres-cluster/README.md)
module names it. Change `postgresql_major` along with the database's. If it's forgotten, the test fails, as the old
archive stops short of the live database's.

## How it checks the data is recent

Before restoring, the test asks Prometheus for the newest WAL segment the live database has archived. The restore has to
get past the start of that segment. This works the same for every database, however rarely its app writes anything, and
needs no access to the live one. It doesn't cover WAL that hasn't been archived yet, which is normally the last few
minutes: `LastFailedArchiveTime` fires if archiving breaks.

## Keeping the backups and the restored data safe

- The credentials can read every database's backups, but can't change or delete them.
- The Barman Cloud plugin is only used for recovery. It must never be in the restored cluster's own `plugins`, or that
  cluster would archive its WAL to the bucket.
- Only the test and the CNPG operator can connect to a restored database, and no app is ever started against one.
- The restored cluster belongs to the test's Job, which is deleted a day after it finishes. So if every attempt fails,
  the cluster is there to look at for a day, then goes too.

## Running one by hand

```shell
kubectl create job -n restore-test --from=cronjob/<database> <database>-manual
kubectl logs -n restore-test -f job/<database>-manual -c restore
kubectl logs -n restore-test -f job/<database>-manual -c check
```

To restore to a point in time instead, set `TARGET_TIME`. This skips the check that the data is recent. Taking the Job's
owner off stops it counting as the weekly test:

```shell
kubectl create job -n restore-test --from=cronjob/<database> <database>-pitr --dry-run=client -o json |
  jq --arg time '<e.g. 2026-08-13T04:00:00Z>' 'del(.metadata.ownerReferences) |
    .spec.template.spec.initContainers[0].env += [{name: "TARGET_TIME", value: $time}]' |
  kubectl create -f -
```

The database must have written something after the target time, or Postgres stops with "recovery ended before configured
recovery target was reached". For a database that's quiet, choose a time just before its last write.

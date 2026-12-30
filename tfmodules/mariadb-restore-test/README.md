# MariaDB restore test

Checks every week that a MariaDB database's backup can be restored. Call it once for each database that's backed up. The
databases belong to self-deploying apps, which install them from their own repos, so the calls are in `coven/apps/`, like
the one in [chrisn-xyz.tf](../../coven/apps/chrisn-xyz.tf).

The test is a CronJob in the `mariadb-restore-test` namespace, which:

1. Restores the newest backup into a new MariaDB with the operator (`restore.py`). It takes the image and volume size from
   the live one, so an upgrade in the app's repo needs no change here.
2. Checks that the backup is under 26 hours old and that the app's database has tables, then checks every table, and
   reads all of it with `mariadb-dump` (`check.sh`).
3. Deletes the database.

`MariaDBRestoreTestOverdue`, in the [kube-prometheus-stack](../kube-prometheus-stack/README.md) module, fires if a test
hasn't succeeded in 8 days.

## Usage

```hcl
module "example_restore_test" {
  source = "../../tfmodules/mariadb-restore-test"

  name               = "example"
  live_namespace     = "example"
  live_mariadb_name  = "example-mariadb-cluster"
  backup_bucket      = local.backup_bucket
  backup_prefix      = "mariadb/example/"
  credentials_secret = module.example_gcp_backup_credentials.restore_test_secret_name
  schedule           = "0 2 * * 2"
  zone               = local.restore_test_zone
}
```

The credentials are an HMAC key of the test's own, which can only read that database's folder, though it can list the names
of every object in the bucket. The [backup-credentials](../backup-credentials/README.md) module makes it alongside the
database's own, with `test_restore = true`.

## Root's password

A physical backup has the live database's users in it, and the operator's probes log in as root. Rather than copy the live
password here, the restored database starts with an `init_file` that sets root's to one made for the test. The app's own
users keep their live passwords, but nothing uses them.

## Keeping the backups and the restored data safe

- The tests have a namespace of their own because they can delete any MariaDB in it, and a MariaDB can use any Secret in
  its namespace. So something that took over one test could read every MariaDB database's backups, but not change them or
  reach the live databases' credentials. The [mariadb-operator](../mariadb-operator/README.md) module makes it, with the
  tests' permissions and network policy.
- The restored database has no backups of its own, so it never writes to the bucket.
- Only the tests and the operator can connect to it, and no app is ever started against it.

## Cleaning up

- If the restore fails or is stopped, the test deletes the database and its volume straight away.
- If a check fails, the database is there to look at until the next attempt. After the last attempt it's kept for a day,
  then deleted with the test's Job.
- If the test crashes during a restore, the volume can be left behind, as the operator makes it before the database it
  belongs to. The next attempt or test starts by deleting it. The names are always the same, so there's only ever one.
- A test that hangs is stopped after 4 hours.

## Running one by hand

```shell
kubectl create job -n mariadb-restore-test --from=cronjob/<name> <name>-manual
kubectl logs -n mariadb-restore-test -f job/<name>-manual -c restore
kubectl logs -n mariadb-restore-test -f job/<name>-manual -c check
```

Don't run the same test twice at once, as each deletes the other's database.

To restore an older backup, set `TARGET_TIME` on both containers, which picks the last one before then and skips the check
that it's recent. Taking the Job's owner off stops it counting as the weekly test:

```shell
kubectl create job -n mariadb-restore-test --from=cronjob/<name> <name>-older --dry-run=client -o json |
  jq --arg time '<e.g. 2026-08-13T04:00:00Z>' 'del(.metadata.ownerReferences) |
    .spec.template.spec.initContainers[].env += [{name: "TARGET_TIME", value: $time}]' |
  kubectl create -f -
```

If the live database has gone, set `LIVE_SPEC` on them too, to JSON with its `image`, `database` and `storage.size`, as the
test can't look them up. `plays/restore.yml` does this.

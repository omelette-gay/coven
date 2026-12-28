# Volume restore test

Checks every month that the Longhorn backup of one volume can be restored. Call it next to the volume, once for each one
that's backed up. The [object-store](../object-store/README.md) module does this for its own volume, when it's given
`restore_test`.

Give each test a night none of the others use, no later than the 28th, so that it runs in February. To see which are
taken, run `kubectl get cronjobs -n volume-restore-test`.

The test is a CronJob in the `volume-restore-test` namespace, which restores the backup as a new volume:

1. Finds the volume behind the live claim, and its newest backup.
2. Makes a Longhorn volume from that backup, then a PV for the volume and a claim for the PV.
3. Starts a pod with the claim mounted, which checks that there are files on it, unless `may_be_empty` is set.
4. Deletes the pod, claim, PV and volume.

The [longhorn](../longhorn/README.md) module makes the namespace and its network policy.

## What it proves

Longhorn stores each block under a hash of its contents, and fails the restore if a block doesn't match. So a restore
that finishes has the data that was backed up, and the test doesn't read the files again. That also means the pod
doesn't need permission to read them, and the number of files doesn't matter.

It doesn't prove that the app can use the files, or notice ones that were already damaged when they were backed up.

## Keeping the live volumes and the restored data safe

- Everything a test makes is called `restore-test-`, the start of the claim's name and a hash of it, and those are the
  only volume, PV, claim and pod its service account can delete. It can't change or delete backups. The tests share a
  namespace, so this guards against mistakes, rather than keeping one test from using another's service account.
- It's allowed to create PVs, which is powerful, as a PV can point at a folder on a node or at any volume. We accept
  that so that the test can use a backup without a StorageClass made for it.
- The restored volume isn't backed up. Nothing can connect to the pod that uses it, and the pod can't connect to
  anything.

## Cleaning up

The test cleans up when it finishes, whether it passed or not, and when it's stopped. If it crashes:

- The next attempt or test starts by deleting what it left. The names are always the same, so there's only ever one set.
- The claim and pod belong to the test's Job, which is deleted a day after it finishes, and the PV and volume are
  deleted with the claim. A volume or PV whose claim hadn't been made yet stays until the next test.
- A test that hangs is stopped after 4 hours.

## Usage

```hcl
module "restore_test" {
  source = "../volume-restore-test"

  claim_namespace = "example"
  claim_name      = "example-data"
  schedule        = "0 5 2 * *"
  zone            = var.restore_test_zone
}
```

## Running one by hand

```shell
kubectl create job -n volume-restore-test --from=cronjob/<claim> <claim>-manual
kubectl logs -n volume-restore-test -f job/<claim>-manual
```

The logs include what Longhorn says about the restore as it goes. If all it says is that a replica failed, the
`longhorn-system` namespace's events and Longhorn's own logs say why.

Don't run the same test twice at once, as each deletes the other's volume.

To test a particular backup, set `BACKUP` to its name. Taking the Job's owner off stops it counting as the monthly test:

```shell
kubectl get backups.longhorn.io -n longhorn-system -l backup-volume=<Longhorn volume>
kubectl create job -n volume-restore-test --from=cronjob/<claim> <claim>-older --dry-run=client -o json |
  jq --arg backup '<backup>' 'del(.metadata.ownerReferences) |
    .spec.template.spec.containers[0].env += [{name: "BACKUP", value: $backup}]' |
  kubectl create -f -
```

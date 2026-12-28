# Volume restore test

Checks every week that the Longhorn backup of Vault's volume can be restored. Called by the platform stack, only where
volumes are backed up. The restore itself (`files/restore.py`) works for any volume, and only the check is about Vault.

The test is a CronJob in the `volume-restore-test` namespace, which does what a real restore does:

1. Finds the volume behind Vault's claim, and its newest backup.
2. Makes a Longhorn volume from that backup, then a PV for the volume and a claim for the PV.
3. Starts a pod on the claim, with the image Vault's StatefulSet has. It reads every file, checks that the newest is
   from the day before the backup or later, and starts Vault, which has to say it's initialised and sealed
   (`files/check-vault.sh`).
4. Deletes the pod, claim, PV and volume.

Vault stays sealed, so only unsealing it by hand would prove more. The test doesn't replace the live claim, as a real
restore would.

`VolumeRestoreTestOverdue`, in the [kube-prometheus-stack](../kube-prometheus-stack/README.md) module, fires if the test
hasn't succeeded in 8 days.

## Keeping the live volumes and the restored data safe

- Everything the test makes is called `restore-test-vault`, and those are the only volume and PV it's allowed to delete.
  It can't change or delete backups.
- It's allowed to create PVs, which is powerful, as a PV can point at a folder on a node or at any volume. We accept that
  so that it's like a real restore.
- The restored volume isn't backed up. Nothing can connect to the pod that uses it, and the pod can't connect to anything.

## Cleaning up

The test cleans up when it finishes, whether it passed or not, and when it's stopped. If it crashes:

- The next attempt or test starts by deleting what it left. The names are always the same, so there's only ever one set.
- The claim and pod belong to the test's Job, which is deleted a day after it finishes, and the PV and volume are deleted
  with the claim. A volume whose claim hadn't been made yet stays until the next test.
- A test that hangs is stopped after 4 hours.

## Running one by hand

```shell
kubectl create job -n volume-restore-test --from=cronjob/vault vault-manual
kubectl logs -n volume-restore-test -f job/vault-manual
```

Don't run two at once, as each deletes the other's volume.

To test a particular backup, set `BACKUP` to its name. Taking the Job's owner off stops it counting as the weekly test:

```shell
kubectl get backups.longhorn.io -n longhorn-system -l backup-volume=<Longhorn volume>
kubectl create job -n volume-restore-test --from=cronjob/vault vault-older --dry-run=client -o json |
  jq --arg backup '<backup>' 'del(.metadata.ownerReferences) |
    .spec.template.spec.containers[0].env += [{name: "BACKUP", value: $backup}]' |
  kubectl create -f -
```

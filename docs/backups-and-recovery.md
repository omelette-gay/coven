# Backups and Recovery

## Who can reach which backups

Each service backs up with its own Google service account, `coven-backup-<service>`, which can only read, write, list
and delete objects in its own folder of the `coven-backups` bucket. A service that is compromised or misconfigured
can't touch another's backups. The exception is that the services with S3-style credentials (Longhorn and the MariaDB
databases) can also list the names of every object in the bucket, as their clients' listings can't be limited to a
folder, but they still can't read, change or delete anything outside theirs.

| Service | Folder | Credentials in Vault |
|---|---|---|
| Longhorn | `backupstore/` | `backups/longhorn/service-account-creds` |
| CNPG databases | `cnpg/<name>/` | `backups/<name>/service-account-key` |
| MariaDB databases | `mariadb/<name>/` | `backups/<name>/service-account-creds` |
| k3s datastore | `k3s/` | `backups/k3s/service-account-key` |

The `backup-credentials` module makes the service account, its access and its keys, which Terraform replaces every 30
days, and syncs them into the service's namespace as a Secret. Call it where you set the service up. See its
[README](../tfmodules/backup-credentials/README.md). The folder in the module's `object_prefix` has to be the one the
service writes to, or its backups fail with a 403.

Each backed-up database has a second account for testing restores ([PostgreSQL](#testing-restores),
[MariaDB](#testing-mariadb-restores)), `coven-restore-<name>`, which can read the database's backups, but can't change or
delete them. Its key is in Vault at `backups/<name>/restore-test-service-account-key`, or
`backups/<name>/restore-test-service-account-creds` for MariaDB.

The accounts and Vault paths use the module's `service_name`, which isn't always the same as the folder's name.

## Recovering deleted backups

Each service can delete its own backups, as most of them manage their own retention. So the bucket has [soft
delete](https://docs.cloud.google.com/storage/docs/soft-delete) on, set in `coven/bootstrap/backups.tf`: anything
deleted or overwritten can be recovered for 14 days. No service can turn this off. Backups that expire normally are
kept for 14 more days too, which we pay for.

You need to be logged in to `gcloud` as an owner of the `coven-omelette-gay` project. If a service has deleted backups
it shouldn't have, first stop it from deleting more. Then list what's been deleted from its folder (the date is when
each object was made, not deleted):

```shell
gcloud storage ls --soft-deleted --exhaustive -l "gs://coven-backups/cnpg/<name>/**"
```

Recover everything that was deleted after a given time. Always set the time, just before the deletion, or this also
brings back every backup that has expired in the last 14 days:

```shell
gcloud storage restore "gs://coven-backups/cnpg/<name>/**" --async --deleted-after-time=<e.g. 2026-08-13T04:00:00Z>
```

This runs in the background, and takes several minutes even for a few objects. Wait until it's `done` before restoring
from the backups:

```shell
gcloud storage operations list gs://coven-backups
```

Add `--allow-overwrite` to go back to an earlier version of objects that have been overwritten. To recover a single
object, give its full path without `--async` or the time.

## Restoring an app's data

`plays/restore.yml` restores one database or volume at a time. This is how to put an app back, whether it's defined
here or deploys itself. The sections for each kind have the details: [volumes](#restoring-a-volume),
[PostgreSQL](#restoring-a-postgresql-database) and [MariaDB](#restoring-a-mariadb-database).

1. **See if the app can undo it.** A restore takes the whole app back, so it also loses everyone else's changes since
   then. Grist keeps old versions of each document (see its [README](../tfmodules/grist/README.md)).
2. **Find out what the app has.** Some things aren't backed up, such as Valkey's volumes. The second command lists each
   workload with the claims it mounts:

   ```shell
   kubectl get clusters.postgresql.cnpg.io,mariadbs.k8s.mariadb.com,pvc -n <namespace>
   kubectl get deployments,statefulsets -n <namespace> \
     -o custom-columns='KIND:.kind,NAME:.metadata.name,CLAIMS:.spec.template.spec.volumes[*].persistentVolumeClaim.claimName'
   ```

   A claim a StatefulSet makes isn't in the last column. It's named `<claim template>-<StatefulSet>-0`.
3. **Decide what to restore, and to when.** Pick a time before the damage, in UTC:

   | What's damaged | What to restore |
   |---|---|
   | The database | Just the database. Files added since then are left on the volume, but nothing refers to them |
   | The volume | The volume. The database can refer to files that aren't on it any more, so restore that to match if it matters more than losing the database's changes |
   | Both, or everything has to match | Both, as below |

4. **Get ready.** Log in with `./login.sh --coven` and `gcloud auth login`. Check that no deploy is running, and don't
   start or merge anything until you've finished. For a self-deploying app's database, check its repo out at the
   deployed commit.
5. **Run the play** for each part.
6. **Check the app's data,** then run a self-deploying app's deploy workflow if its database went back to an earlier
   time, as the play doesn't run its migrations.
7. **Delete the old volumes** once you're sure you don't need them, with the commands the play printed.

### Restoring a database and a volume to match

Restore the volume first, as it can only go back to one of its backups, which are 12 hours apart. A PostgreSQL database
can go back to any moment, so restore that to when the volume's backup was taken.

1. Restore the volume, with `time` set to the time you picked. List the app in `workloads` as well as the object store,
   so that nothing uses the files while they change. For Vikunja:

   ```shell
   uv run ansible-playbook -i coven/inventory plays/restore.yml -e kind=volume -e namespace=vikunja \
     -e name=vikunja-object-store-data -e workloads=deployment/vikunja-rustfs,deployment/vikunja -e time=<time>
   ```

   When it asks for confirmation, **note when the backup was taken**, which is after "Restores to".
2. Restore the database to exactly that time:

   ```shell
   uv run ansible-playbook -i coven/inventory plays/restore.yml -e kind=postgres -e namespace=vikunja \
     -e name=db-cluster -e workloads=deployment/vikunja -e time=<when the volume's backup was taken>
   ```

The app runs in between, with files older than its database. Ask people not to use it until both are done, as the
second restore loses anything they do.

These have both:

| App | Volume and its workloads | Database and its workloads |
|---|---|---|
| Vikunja (`vikunja`) | `vikunja-object-store-data`: `deployment/vikunja-rustfs,deployment/vikunja` | PostgreSQL `db-cluster`: `deployment/vikunja` |
| Outline (`outline`) | `outline-object-store-data`: `deployment/outline-rustfs,deployment/outline` | PostgreSQL `db-cluster`: `deployment/outline` |
| Grist (`grist`) | `grist-object-store-data`: `deployment/grist-rustfs,deployment/grist` | PostgreSQL `db-cluster`: `deployment/grist` |
| GlitchTip (`glitchtip`) | `glitchtip-rustfs-data`: `deployment/glitchtip-rustfs,deployment/glitchtip-web` | PostgreSQL `db-cluster`: `deployment/glitchtip-web` |
| chrisn.xyz (`chrisn-xyz`) | `chrisn-xyz-object-store-data`: `deployment/chrisn-xyz-rustfs,deployment/chrisn-xyz` | MariaDB `chrisn-xyz-mariadb-cluster`: `deployment/chrisn-xyz` |

- **Grist has to be stopped with its volume.** It keeps working copies of open documents, and would save them over the
  restored ones.
- **chrisn.xyz's database can't match exactly.** MariaDB is only backed up nightly, so the same `time` restores the
  last backup before then. Any uploads since that backup are left on the volume, but not in the media library.
- **Home Assistant** (`home-assistant`) has a PostgreSQL database and two volumes, but keeps its settings on the
  volumes and its history in the database, so they don't have to match.

## Disk volumes

Longhorn will back up any volume where the PVC has the correct labels on it. The labels to add are:

```yaml
      recurring-job.longhorn.io/source: enabled
      recurring-job.longhorn.io/nightly-backup: enabled
```

They're backed up twice a day, at 07:30 and 19:30 UTC, and the last 14 backups are kept, which is a week's worth.

Volumes without the labels above aren't backed up, and have no snapshots to revert to. Longhorn trims their filesystems
weekly (`weekly-trim`), so space their apps free goes back to the node. Backed-up volumes aren't trimmed, as the
snapshot each backup leaves holds their data.

### Restoring a volume

`plays/restore.yml` replaces a live volume with one restored from its Longhorn backups. It works for any claim that's
labelled for backup, whether Terraform, Helm or a StatefulSet made it. Log in with `./login.sh --coven`, then run it from
the repo root:

```shell
uv run ansible-playbook -i coven/inventory plays/restore.yml -e kind=volume \
  -e namespace=<namespace> -e name=<claim> -e workloads=deployment/<app>[,statefulset/<other>] \
  [-e time=<UTC, e.g. 2026-08-13T04:00:00Z>]
```

`workloads` is everything that mounts the volume. Leave them running, as the play stops them and has to know how many
replicas to start again. For an [object store](../tfmodules/object-store/README.md), that's RustFS's deployment, and
list the app's too, so that it doesn't use the files while they change. `time` restores the last backup before then.
Without it, the newest one is restored. The play says which when it asks for confirmation. Then it:

1. Restores the backup to a new Longhorn volume, while the app is still running
2. Stops the workloads, and waits for the old volume to detach
3. Replaces the claim with the same one for the new volume, keeping the old volume
4. Starts the workloads, and takes a backup of the new volume

So the app is only down for steps 2 to 4, not while the backup downloads. Everything written since the backup is lost from
the app, but is still on the old volume.

If the backup can't be restored, the app hasn't been touched. If it fails before replacing the claim, it starts the
workloads again. **If it stops at any point after it starts restoring, fix the problem and run the command it printed**,
which has `-e volume=<new volume>` instead of `time`. It carries on from wherever it had got to. The exception is a backup
that Longhorn can't restore: the play deletes the new volume, so start again with an earlier `time`.

**To go back to the old volume**, or any other the claim has had or that was restored for it, run it again with
`-e volume=<its name>`. It finishes by listing them, and printing how to delete one and its backups once you're sure you
don't need it. Do that by hand, as Longhorn no longer expires an old volume's backups.

Try not to deploy the app until it has finished. If a deploy does make the claim again before the play does, it gets the
restored volume, not an empty one.

- **If the claim has gone,** for example because the namespace was deleted, deploy the app first, which makes an empty
  volume. Then restore over it, with `time` set to before the empty volume's first backup, if it has had one.
- **If it can't tell which zone the app runs in,** set `zone`. This happens when an older volume, whose PV has no node
  affinity, isn't attached to a node. The zone needs a node that's ready, but the others can be down.
- **If the app's old pod is stuck on a node that has died,** delete it with `kubectl delete pod --force`, or the play stops
  because it's still using the volume. This hasn't been tried.
- **To restore Vault's volume,** use `./bootstrap-auth.sh --coven` for access if Vault is down. Vault starts sealed, so
  [unseal it](./vault.md#restarting-and-unsealing) while the play waits for it to be ready. This hasn't been tried.
- **If strix has been rebuilt,** follow [its own steps](#disaster-recovery-rebuilding-the-controller) instead.

### Testing volume restores

Every month, a CronJob in the `volume-restore-test` namespace restores a volume's newest backup into a scratch volume on
grimhilde, checks that it mounts and has files on it, and deletes it. Each volume has its own, on its own night. Every
volume that's labelled for backup needs one, including a self-deploying app's, which has to be added by hand, as Home
Assistant's are in `coven/apps/home-assistant.tf`. `VolumeRestoreTestOverdue` fires if a volume hasn't had a successful
test for 35 days, including if it has no test.

To test a restore yourself, including from a particular backup, see
[running one by hand](../tfmodules/volume-restore-test/README.md#running-one-by-hand). It doesn't touch the live volume.
After upgrading Longhorn, run one rather than waiting for the next night a test is due.

### Moving a volume to another zone

Each volume has one replica, in the zone of the node its first pod ran on, and its PV has node affinity for that zone
([ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)). Older PVs may have none, so that only
grimhilde's taint keeps their pods on strix. A PV's node affinity can't be changed, so to move a volume to another zone
(because its workload has to run somewhere else, or a node is being replaced), copy it onto a new volume in the new zone
under the same claim name. Longhorn copies a volume by cloning it: a new claim with the old one as its `dataSource`. A
clone can't take its source's name, so it takes two: to a temporary claim in the new zone, then back to the original
name.

This needs the workload stopped for as long as the copies take, which is about as long as reading the volume twice
(across the WireGuard tunnel if it's moving between sites). It doesn't touch the volume's backups, but the new volume
has a new name, so its backups start again from a full one, and the old volume's stay in GCS until they're deleted.

1. Stop the workload (`kubectl -n <namespace> scale deployment/<name> --replicas=0`, or the StatefulSet), and wait for
   the volume to show as detached in Longhorn.

2. Keep the old volume until the move is done, and save the claim, which you'll need to recreate it:

   ```shell
   NS=<namespace> CLAIM=<claim> ZONE=<zone to move to>
   PV=$(kubectl -n $NS get pvc $CLAIM -o jsonpath='{.spec.volumeName}')
   SIZE=$(kubectl -n $NS get pvc $CLAIM -o jsonpath='{.status.capacity.storage}')
   kubectl patch pv $PV --type=merge -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
   kubectl -n $NS get pvc $CLAIM -o yaml > $CLAIM.yaml
   ```

   A clone must be exactly the size of its source, which is the claim's capacity, not necessarily what it requests.

3. Clone it to a temporary claim, with a pod in the new zone to use it. The StorageClass waits for a pod before
   creating a volume, and creates it in that pod's zone:

   ```shell
   kubectl apply -f - <<YAML
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata: {name: $CLAIM-move, namespace: $NS}
   spec:
     storageClassName: longhorn
     accessModes: [ReadWriteOnce]
     resources: {requests: {storage: $SIZE}}
     dataSource: {kind: PersistentVolumeClaim, name: $CLAIM}
   ---
   apiVersion: v1
   kind: Pod
   metadata: {name: $CLAIM-move, namespace: $NS}
   spec:
     nodeSelector: {topology.kubernetes.io/zone: $ZONE}
     tolerations: [{key: coven.omelette.gay/location, value: gs, effect: NoSchedule}]
     securityContext: {runAsNonRoot: true, runAsUser: 65534, seccompProfile: {type: RuntimeDefault}}
     containers:
       - name: hold
         image: busybox:1.38.0
         command: [sleep, infinity]
         securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
         volumeMounts: [{name: data, mountPath: /data}]
     volumes: [{name: data, persistentVolumeClaim: {claimName: $CLAIM-move}}]
   YAML
   kubectl -n $NS wait pod $CLAIM-move --for=condition=Ready --timeout=30m
   kubectl -n $NS delete pod $CLAIM-move
   ```

   The pod only starts once the clone is complete.

4. Replace the claim with a clone of the temporary one. Copy `metadata.labels` from the saved claim (the
   `recurring-job.longhorn.io` ones are what keep it backed up), and any `meta.helm.sh/` and `helm.sh/` annotations
   (without them, the chart that made the claim can't upgrade).

   ```shell
   kubectl -n $NS delete pvc $CLAIM
   kubectl apply -f - <<YAML
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata:
     name: $CLAIM
     namespace: $NS
     labels: {<the saved claim's labels>}
     annotations: {<the saved claim's Helm annotations, if any>}
   spec:
     storageClassName: longhorn
     accessModes: [ReadWriteOnce]
     resources: {requests: {storage: $SIZE}}
     dataSource: {kind: PersistentVolumeClaim, name: $CLAIM-move}
   YAML
   ```

5. Start the workload. It's what places this volume, so it must be pinned to the new zone (by a `nodeSelector` or
   node affinity) or only able to run there. Check that the new PV has node affinity for the new zone, that the
   Longhorn volume is healthy with one replica, and that the app's data is there.

6. Tidy up: delete the temporary claim, which deletes its volume, and the old volume, which the Retain policy kept:

   ```shell
   kubectl -n $NS delete pvc $CLAIM-move
   kubectl delete pv $PV
   kubectl -n longhorn-system delete volumes.longhorn.io $PV
   ```

   If the old volume was backed up, its backups are now orphaned: delete them from Longhorn's backup page once the
   new volume has backups of its own.

## Minecraft worlds

The `minecraft` module's backup sidecar saves the world with restic once a day into a repository on the server's
`<server_id>-minecraft-restic` volume, and keeps 7 daily and 4 weekly snapshots. Longhorn backs that volume up
off-site. The repository's password is in Vault at `minecraft/<server_id>/restic`, and in the
`<server_id>-restic-password` Secret.

To restore the world, stop the server and run restic in a temporary pod that mounts both volumes. The `mc-backup`
image has restic in it:

```shell
ID=girlsclub; NS=minecraft-$ID
kubectl -n $NS scale deployment/$ID-minecraft --replicas=0
kubectl -n $NS apply -f - <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: restic-restore
spec:
  securityContext: {runAsUser: 1000, runAsGroup: 3000, fsGroup: 2000, runAsNonRoot: true}
  containers:
    - name: restic
      image: itzg/mc-backup:<the tag in tfmodules/minecraft/main.tf>
      command: [sleep, infinity]
      env:
        - {name: RESTIC_REPOSITORY, value: /backups/restic}
        - name: RESTIC_PASSWORD
          valueFrom: {secretKeyRef: {name: $ID-restic-password, key: restic-password}}
      volumeMounts:
        - {name: data, mountPath: /data}
        - {name: backups, mountPath: /backups}
  volumes:
    - {name: data, persistentVolumeClaim: {claimName: $ID-minecraft-datadir}}
    - {name: backups, persistentVolumeClaim: {claimName: $ID-minecraft-restic}}
YAML
kubectl -n $NS exec -it restic-restore -- restic snapshots
```

Restore the snapshot you want (`latest`, or an ID from the list) over the world. The snapshots are of `/data`:

```shell
kubectl -n $NS exec -it restic-restore -- restic restore latest:/data --target /data
kubectl -n $NS delete pod restic-restore
kubectl -n $NS scale deployment/$ID-minecraft --replicas=1
```

If the restic volume itself is lost, [restore it from Longhorn's backups](#restoring-a-volume) first.

## PostgreSQL databases

Postgres databases are backed up using the cloudnative-pg operator. You will first need to make credentials for the
database with the `backup-credentials` module (`credential_type = "sa-key"`, an `object_prefix` of `cnpg/<db-name>/`,
and the database's namespace and a name for the Secret), which writes them to Vault at
`backups/<db-name>/service-account-key` and syncs them into that namespace using the External Secrets Operator. Then you
can add the following to the Helm chart used to deploy the cluster:

```yaml
  backups:
    enabled: true
    method: plugin
    pluginConfiguration:
      name: barman-cloud.cloudnative-pg.io
    provider: google
    google:
      bucket: coven-backups
      path: /cnpg/<db-name>/
    secret:
      name: <gcp-backup-creds-secret-name>
      create: false
    scheduledBackups:
      - name: daily-backup
        schedule: "0 0 9,21 * * *" # e.g., for 9am and 9pm
        backupOwnerReference: self
        method: plugin
        pluginConfiguration:
          name: barman-cloud.cloudnative-pg.io
```

This will create daily snapshots, as well as enabling continuous backup of the WALs to allow finer-grained
point-in-time recovery.

CNPG deletes a database's backups after 30 days (7 for Home Assistant's, set by `backups.retentionPolicy` in its own
repo), but only from the archive it's writing to. A lifecycle rule on the
bucket, in `coven/bootstrap/backups.tf`, deletes anything in `cnpg/` after 90 days, which cleans up archives nothing
writes to any more: those from before a major upgrade or a restore, or from an app we've removed. If a database's backups
stop, it would delete the last of them too, so don't leave `CNPGNoRecentBackups` firing.

### Restoring a PostgreSQL database

`plays/restore.yml` replaces a live database with one restored from its backups, either to the end of its archive or to
a point in time. It works for every database with a [restore test](#testing-restores), including the self-deploying
apps'. Log in with `./login.sh --coven` and `gcloud auth login`, as someone with access to the `coven-omelette-gay`
project, then run it from the repo root:

```shell
uv run ansible-playbook -i coven/inventory plays/restore.yml -e kind=postgres \
  -e namespace=<namespace> -e name=<cluster> -e workloads=deployment/<app>[,statefulset/<other>] \
  [-e chart=<folder>] [-e time=<UTC, e.g. 2026-08-13T04:00:00Z>]
```

- `workloads` is everything that connects to the database. If you miss one, the play stops before changing the database,
  and says what's still connected.
- `chart` is only for the self-deploying apps, whose database is part of their own chart. It's the chart's folder in a
  checkout of the app's repo (e.g. `~/Code/wedding/charts/wedding`), which has to be at the commit that's deployed. The
  play says how to get it there if it isn't.

It asks for confirmation, then:

1. Stops the workloads, and archives the database's newest changes
2. Copies the database's archive to `<archive>-before-restore-<date>`, in the same folder, and runs the restore test on
   the copy, for the time you gave
3. Deletes the database, keeping its volumes, and clears the original archive, as a new database can't archive to one
   that isn't empty
4. Runs `helm upgrade` with the chart's settings for restoring from the copy, which creates the database again
5. Once it's restored, runs `helm rollback` to put the original values back
6. Takes a backup, and starts any workloads Helm hasn't already

Don't deploy the app until it has finished, or merge anything to `main` here, as that deploys every database made by our
Terraform. It won't start unless every node is ready, as the restore test only runs on grimhilde.

If it fails before deleting the database, it starts the workloads again, and nothing has changed. If it's killed before
then, they're still stopped, so run it again with the same settings. **If it stops after that, fix the problem and run it
again with `-e copy=<name>` added.** It prints the whole command. It carries on from step 3. Only delete the new
`Cluster` if its primary can't be restored (see `kubectl cnpg status`), as the app may already be using it.

**To restore to a different time afterwards**, use the copy, as the new archive only starts from the restored database.
This loses everything written since the first restore:

1. Scale the workloads down, and delete the `Cluster`
2. Replace the archive with the copy:

   ```shell
   gcloud storage rm --recursive gs://coven-backups/cnpg/<folder>/<archive>/
   gcloud storage rsync --recursive gs://coven-backups/cnpg/<folder>/<copy> gs://coven-backups/cnpg/<folder>/<archive>
   ```
3. Scale the workloads back up, though they won't work yet, and run the play again with the new time and without `copy`

To restore Keycloak itself, get access with `./bootstrap-auth.sh --coven`, as you can't log in through Keycloak.

After restoring a self-deploying app's database to a point in time, run the app's deploy workflow. The play doesn't run
the app's database migrations, so any since then are missing.

CNPG leaves 5 minutes between restarting databases, so the restore test can take that much longer if another has just been
restarted.

Check the app's data afterwards. The play finishes by printing how to delete the old volumes, once you're sure you don't
need them. The bucket deletes the copy after 90 days.

If the database is down, or its archiving is failing, the play says so when it asks for confirmation. It can still restore
what's in the archive, even if the `Cluster` has been deleted, as long as its Helm release is there. Changes that hadn't
been archived yet are lost, which is normally the last 5 minutes at most.

Grafana keeps everything it has in its database (`grafana-db-cluster` in `monitoring`), on no volume of its own. The
dashboards, datasources and alert rules we provision are rebuilt from files and ConfigMaps whenever it starts, so what
a restore recovers is its users, preferences, stars and anything else made in its UI. Silences are kept in
Alertmanager, not Grafana.

Outline encrypts some of what it keeps in its database with its `SECRET_KEY`, which is in Vault at
`outline/secret-key`. A restored database is only usable with the same key, so never rotate it.

### Rebuilding an instance

A standby can be thrown away and rebuilt from the primary: when its volume has failed, or to give it a new volume (for
example in another zone, or with the StorageClass's current settings). Each instance's volume has one replica, so
this is also how a CNPG volume moves, rather than [moving it](#moving-a-volume-to-another-zone).

Only ever rebuild a standby. To rebuild the primary's instance, switch over first
(`kubectl cnpg promote -n <namespace> <cluster> <standby>`), and rebuild it once it's a standby. The
`switch-to-preferred-zone` job switches back afterwards if the new primary isn't in the cluster's preferred zone.

```shell
kubectl cnpg status -n <namespace> <cluster>     # the cluster is healthy, and which instance is the standby
kubectl cnpg destroy -n <namespace> <cluster> <standby's number, e.g. 2>
```

`destroy` deletes the instance's pod and claim, and with them its volume. CNPG then adds a new instance with the next
number, copied from the primary by a join job. The job has the cluster's tolerations and anti-affinity, so the new
instance goes on the other node and its volume is created in that node's zone. It takes as long as copying the database
(over the WireGuard tunnel for one on grimhilde). It's done when `kubectl cnpg status` shows the cluster healthy with
both instances streaming. Backups aren't affected: they're taken from the cluster, not from either volume.

### Testing restores

Every week, a CronJob in the `postgres-restore-test` namespace restores each database's newest backup into a scratch
cluster on grimhilde, checks that it's as recent as the live database's archive, reads all of it, and deletes it.
`PostgresRestoreTestOverdue` fires if that hasn't worked for 8 days. The `postgres-cluster` module sets a test up for
every database it backs up. A self-deploying app's has to be added by hand, as wedding's is in `coven/apps/wedding.tf`
and Home Assistant's is in `coven/apps/home-assistant.tf`.

To try a restore yourself, including to a point in time, see
[running one by hand](../tfmodules/postgres-restore-test/README.md#running-one-by-hand). It doesn't touch the live
database, so it's also a safe way to check a point in time before restoring to it for real.

### Major upgrades

Changing a cluster's `version.postgresql` to a newer major upgrades it in place with `pg_upgrade` (see
[ADR 009](./adr/009-take-postgres-images-from-a-shared-image-catalog.md)). Every instance stops while it runs, so the
app is down for a few minutes, and the standbys are deleted and cloned again afterwards. The cluster has to be on the
same Debian release before and after, which it is as long as it takes its image from the catalog.

The upgraded database is a new database system, so before upgrading one that's backed up:

- Give its WAL archive a new name in the same change, by setting the barman-cloud plugin's `serverName` (in
  `cluster.plugins`) to one that includes the new major, e.g. `db-cluster-pg18`. Otherwise its WAL overwrites the old
  archive's, which then can't be restored. The old archive stays where it was, and the bucket deletes each backup in it
  after 90 days.
- For a self-deploying app whose restores are [tested](#testing-restores), change the test's `postgresql_major` and
  `backup_server_name` in this repo at the same time, or it keeps restoring the old archive and fails.
- Take a backup straight after the upgrade, rather than waiting for the next scheduled one. Backups and WAL from before
  the upgrade can only restore the old major version, so until then there's nothing to restore the new one from:

  ```sh
  kubectl cnpg backup <cluster> -n <namespace> --method plugin --plugin-name barman-cloud.cloudnative-pg.io
  ```

- `pg_upgrade` doesn't keep the query planner's statistics, so run `ANALYZE` afterwards:
  `kubectl cnpg psql <cluster> -n <namespace> -- <database> -c 'ANALYZE'`.

If the upgrade fails, set `version.postgresql` back. The operator deletes the failed upgrade job and starts the old
version again on the untouched data.

## MariaDB databases

To backup MariaDB databases, first make credentials for the database with the `backup-credentials` module
(`credential_type = "hmac"`, an `object_prefix` of `mariadb/<db-name>/`, and the database's namespace and a name for the
Secret), which writes them to Vault at `backups/<db-name>/service-account-creds` and syncs them into that namespace using
the External Secrets Operator.

Then to enable backups, you can add this block to the Helm chart:

```yaml
  physicalBackups:
    - name: nightly
      schedule:
        cron: "18 22 * * *" # for 22:18 for example
      storage:
        s3:
          bucket: coven-backups
          prefix: mariadb/<db-name>
          region: europe-west2
          endpoint: storage.googleapis.com
          accessKeyIdSecretKeyRef:
            name: <gcp-backup-creds-secret-name>
            key: AWS_ACCESS_KEY_ID
          secretAccessKeySecretKeyRef:
            name: <gcp-backup-creds-secret-name>
            key: AWS_SECRET_ACCESS_KEY
      compression: gzip
```

### Restoring a MariaDB database

`plays/restore.yml` replaces a live database with one restored from its backups, like
[the PostgreSQL one](#restoring-a-postgresql-database). It works for any MariaDB with one replica that's in an app's own
chart and has a [restore test](#testing-mariadb-restores). Log in in the same way, then run it from the repo root:

```shell
uv run ansible-playbook -i coven/inventory plays/restore.yml -e kind=mariadb \
  -e namespace=<namespace> -e name=<release>-mariadb-cluster -e workloads=deployment/<app>[,statefulset/<other>] \
  -e chart=<folder> [-e time=<UTC, e.g. 2026-08-13T04:00:00Z>]
```

`workloads` and `chart` are the same as for PostgreSQL. There are no binary logs to replay, so **`time` restores the last
backup before then**, which can be up to a day earlier. The play says which one when it asks for confirmation. Then it:

1. Stops the workloads, and takes a last backup. Without `time`, that's the one it restores, so nothing is lost
2. Runs the restore test on the backup it's going to restore
3. Deletes the database, keeping its volume, along with its finished backup Jobs, as they would stop its claim from going
4. Runs `helm upgrade` with the chart's settings for restoring that backup, which creates the database again
5. Once it's restored, runs `helm rollback` to put the original values back
6. Takes another backup, and starts any workloads Helm hasn't already

Don't deploy the app until it has finished. A deploy during the restore makes the operator start an empty database
instead. The play notices, and says what to do.

If the database is down, there's no last backup, so it restores the newest one there is, and everything since is lost. If
it's up but the last backup fails, for example because the data is damaged, add `-e final_backup=false` to go ahead
without one.

If it fails before deleting the database, it starts the workloads again, and nothing has changed. If it's killed before
then, they're still stopped, so run it again with the same settings. **If it stops after that, fix the problem and run the
command it printed,** which has `-e backup=<when it was taken>` instead of `time`. It tests the backup again if it still
has to create the database, then carries on from step 4.

If the backup itself turns out to be no good, for example because root's password has changed since, delete the new
`MariaDB` and carry on with another one's time in `backup`. The play lists them.

To restore to a different time afterwards, run it again with the new time. Restoring doesn't change any of the backups,
which are kept for 30 days.

After restoring to an earlier time, run the app's deploy workflow, as the play doesn't run its database migrations. Check
the app's data too. The play finishes by printing how to delete the old volume, once you're sure you don't need it.

**Never delete the `<release>-mariadb-cluster-root` Secret,** even if you uninstall the chart. Root's password has to match
the one in the backup, or the operator can't log in and the restored database is never ready. The play checks that it
matches the live database's, but can't tell if it has changed since an older backup.

### Testing MariaDB restores

Every week, a CronJob in the `mariadb-restore-test` namespace restores each MariaDB database's newest backup into a scratch
database on grimhilde, checks that it's recent and undamaged, reads all of it, and deletes it. `MariaDBRestoreTestOverdue`
fires if that hasn't worked for 8 days. Every MariaDB that's backed up needs one, which has to be added by hand, as
`chrisn-xyz`'s is in `coven/apps/chrisn-xyz.tf`.

To try a restore yourself, including from an older backup, see
[running one by hand](../tfmodules/mariadb-restore-test/README.md#running-one-by-hand). It doesn't touch the live database.

## K3s control plane & SQLite state

The k3s API datastore is a SQLite database (`/var/lib/rancher/k3s/server/db/state.db`) on the controller.
The `omelette.k3s-backup` Ansible role installs a systemd timer (`k3s-datastore-backup.timer`) which takes a snapshot of
it every 6 hours (`k3s_backup_interval_hours`). If strix was down when a backup was due, it runs as soon as strix boots.

Snapshots are deleted after 14 days by a lifecycle rule on the bucket in
[coven/bootstrap/backups.tf](../coven/bootstrap/backups.tf), which only applies to objects under `k3s/`.

This means we can lose up to about 6.5 hours of cluster state. That's fine, because almost everything in the datastore
is recreated by Ansible, Terraform and app deploys, and the data that matters is backed up separately by Longhorn,
CNPG and MariaDB (above).

To take a backup straight away, run `sudo systemctl start k3s-datastore-backup` on strix, and check how it went with
`journalctl -u k3s-datastore-backup`.

For why we take snapshots rather than replicating continuously, and what does and doesn't protect a snapshot, see
[ADR 001](./adr/001-replace-litestream-with-snapshots.md).

### Checking a backup can be restored

`k3s-datastore-backup-verify` checks the newest snapshot without touching the live datastore. The
`k3s-datastore-backup-verify` systemd timer runs it every day, and `K3sDatastoreBackupVerifyOverdue` fires if it hasn't
passed for 3 days. Also run it on strix after anything changes how backups are taken:

```shell
sudo k3s-datastore-backup-verify
```

It downloads the newest snapshot to the temporary directory, and verifies it.
It prints `PASS` or `FAIL` for each check and exits non-zero if any fail. It doesn't start k3s from the snapshot.

### Automatic restore when the datastore is missing

When the Ansible playbook runs, `omelette.k3s-backup` runs before k3s is installed or started (see
[plays/configure-hosts.yml](../plays/configure-hosts.yml)). If `state.db` doesn't exist on the controller, it runs
`k3s-datastore-restore`, which downloads the newest snapshot, checks its integrity and puts it in place. If `state.db`
exists it does nothing at all, so it can never overwrite a running cluster's datastore.

If there are no snapshots for the host, it does nothing and k3s creates a new, empty cluster. But if it can't list the
bucket at all (for example because the credentials are wrong) it fails the playbook, rather than letting k3s start an
empty cluster when there may be a backup it couldn't see.

### Disaster recovery: rebuilding the controller

> [!WARNING]
> **This procedure has never been carried out end to end.** The only part that has been verified on coven is the
> non-destructive `k3s-datastore-backup-verify` check above. Everything below is based on how the Ansible role and k3s
> are designed to work, not on having done it. Read it all before starting, and expect to have to adapt it. If you
> ever use it, please update this section with what actually happened.

Use this if strix's datastore is lost or corrupted, or strix has to be rebuilt. strix is the only controller, so the
Kubernetes API, and with it Vault, will be down throughout.

1. **Check there's a usable snapshot.** If k3s is still running, run `sudo k3s-datastore-backup-verify`. It compares
   the snapshot with the live cluster, so without `state.db` or a working API it fails, however good the snapshot is.
   Otherwise look in the bucket in the GCP console, under `coven-backups/k3s/strix/`. The restore uses the newest
   `state-*.db.gz`. If the newest one is bad (e.g. it was taken after whatever went wrong), see
   [restoring an older snapshot](#restoring-an-older-snapshot) instead.
2. **Get strix to a state where the restore will run.**
   - If strix is being rebuilt from scratch, install Rocky Linux 9 with the same hostname and set up SSH access so
     Ansible can reach it as before.
   - If the existing install is still there, stop k3s with `sudo systemctl stop k3s` and move its server state out of
     the way, so that the restore runs and k3s doesn't find state on disk that doesn't match the restored datastore:
     `sudo mv /var/lib/rancher/k3s/server /var/lib/rancher/k3s/server.broken-$(date +%F)`. Don't delete it until the
     cluster is working again. (Unverified: k3s may well cope with keeping `server/tls` and `server/cred`, as they
     should match the bootstrap data, but moving the whole directory is the safer option.)
3. **Get credentials, as Vault will be down.**
   - GCP: run `gcloud auth application-default login` as someone with access to the `coven-omelette-gay` project. The
     playbook needs this to read the cluster token from Secret Manager.
   - The backup service account key: create a new one in the GCP console (IAM → Service accounts → `coven-backup-k3s` →
     Keys → Add key → JSON) and save it locally. Delete it once Vault is back, as Terraform manages the usual key.
4. **Run the host part of the playbook against strix only**, passing the key in place of the Vault lookup.
   This playbook only configures the hosts (the cluster's services are in Terraform), and `bootstrap=true` skips the
   lookups of WireGuard's keys in Vault.

   strix's k3s uses its WireGuard interface, `wg0`, and that interface's address, so `wg0` has to exist, but the tunnel
   doesn't have to work. **If strix was reinstalled,** make `wg0` with temporary keys, by adding the three `wireguard_`
   lines below. grimhilde stays `NotReady` until step 8 puts the real keys back. **If the existing install is still
   there,** leave those lines out, and its `wg0` is left as it is:

   ```shell
   uv run ansible-playbook -i coven/inventory plays/configure-hosts.yml --limit strix -e bootstrap=true \
     -e wireguard_private_key="$(openssl rand -base64 32)" \
     -e wireguard_server_public_key="$(openssl rand -base64 32)" \
     -e wireguard_server_preshared_key="$(openssl rand -base64 32)" \
     --extra-vars "k3s_backup_gcp_service_account_json='{{ lookup(\"file\", \"path/to/gcp-service-account.json\") }}'"
   ```

   The "Restore the k3s datastore from the newest backup if it is missing" task should report a change, and its output
   should include the name of the snapshot it restored.

   (Unverified: that k3s starts with `wg0` up but nothing at the other end of the tunnel.)
5. **Check k3s is up** with `sudo k3s kubectl get nodes` on strix.
6. **If strix's disks were lost, restore its Longhorn volumes**, Vault's first. Skip this if only the datastore was
   lost: Longhorn's data is in `/var/lib/longhorn`, so the volumes come back as they were. Each volume has a single
   replica, on the node it runs on ([ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)), so
   a volume on strix has no other copy in the cluster, and its Longhorn volume will be faulted. The restored datastore
   still has each volume's PV and claim, so restore each backup to a Longhorn volume with the same name, and the
   existing PV picks it up:
   - Longhorn reads its backups with the credentials in the restored datastore's `gcp-backup-creds` Secret. If its key
     was rotated after the snapshot was taken, make a temporary HMAC key for Longhorn's service account in the GCP
     console, put it in that Secret by hand, and delete the key once Terraform has put the usual one back.
   - In Longhorn's UI, delete the faulted volume, then restore its latest backup (on the Backup page) with the same
     name. It gets one replica. With best-effort data locality, Longhorn moves the replica to strix once the volume is
     attached there.
   - Vault's volume (`vault/data-vault-0`) first, then **unseal Vault** (see
     [diagnosing issues](./diagnosing-issues.md#vaultissealed)). The rest can follow in any order.
   - `kubectl get pvc -A -l recurring-job.longhorn.io/nightly-backup=enabled` lists the volumes with Longhorn backups.
     The rest have no off-site copy of their own:
     - CNPG instances: the standby on grimhilde survives, and CNPG fails over to it. Then
       [rebuild](#rebuilding-an-instance) the instance that was on strix. If grimhilde's copy is lost too, restore
       the database from Barman (above), if it's backed up there.
     - MariaDB databases: restore from their own backups (above).
     - Minecraft's world: restore from the restic repository in its `restic` volume, which Longhorn does back up
       (see [Minecraft worlds](#minecraft-worlds)).
     - Prometheus, Loki and its RustFS store, Alertmanager, Grist's Valkey, the mail queue and Trivy's database: these
       are lost. Delete each faulted volume, claim and PV, and let the workload make new ones.

   Losing grimhilde instead (without needing this runbook) loses the volumes there, including one instance of each CNPG
   database. CNPG fails over to strix if that was the primary. Once a new grimhilde has joined with the same zone label
   and taint, restore the volumes that have Longhorn backups the same way (their PVs have node affinity for `gs`, so
   they wait for it), and rebuild the CNPG instances.
7. **Unseal Vault** if you didn't in step 6.

   If Vault had to be rebuilt without its backup, Terraform won't generate its secrets again by itself, as it remembers
   having written them. Increase the `revision` of each [generated secret](../tfmodules/generated-secret/README.md),
   except any that encrypt data you still have, which can't be read with a new one.
8. **Run the normal deploy** by running the "Deploy cluster configuration" GitHub Actions workflow by hand, so that
   everything, including the cluster's services and the normal backup credentials, is put back as it should be. It
   applies the three Terraform stacks in order, then configures the hosts, even if a stack failed.

   If you used temporary WireGuard keys in step 4, grimhilde is still `NotReady` while the stacks are applied, so some
   may fail. Once the workflow has finished, run `sudo systemctl restart wg-quick@wg0` on strix, as Ansible doesn't
   restart `wg0` when its keys change. Check that grimhilde becomes `Ready`, then run the workflow again.

   Then delete the service account key you created in step 3.
9. **Expect things to be out of date.** Anything that changed in the cluster after the snapshot was taken (up to about
   6.5 hours) is lost. Ansible, Terraform and app deploys put back most of it, so re-run the Terraform workflow and any
   app deploys from that window. CNPG and MariaDB can be restored from their own backups if their data doesn't
   match.
10. **Check backups are running again:** `systemctl list-timers k3s-datastore-backup.timer` on strix should show the
    next run, and the `K3sDatastoreBackupStale` and `K3sDatastoreBackupMissing` alerts shouldn't be firing.

#### Restoring an older snapshot

The automatic restore always uses the newest snapshot. To use an older one, do steps 2 and 3 above, then run this on
strix, with k3s stopped, no `state.db`, and the backup role installed by an earlier Ansible run:

```shell
sudo -i
. /usr/local/lib/k3s-backup/common.sh
cd "$(mktemp -d /var/tmp/k3s-restore.XXXXXX)"
rclone lsf "$K3S_BACKUP_REMOTE/"                          # pick the snapshot you want
rclone copyto "$K3S_BACKUP_REMOTE/state-<timestamp>.db.gz" state.db.gz
gunzip state.db.gz
sqlite3 state.db "PRAGMA integrity_check;"                # must print "ok"
install -d -m 0700 /var/lib/rancher/k3s/server/db
install -m 0600 state.db /var/lib/rancher/k3s/server/db/state.db
```

Then carry on from step 4. The restore task will see that `state.db` exists and leave it alone.

### Backup credentials going stale

The backup service account key on strix is written by Ansible. Terraform replaces the key every 30 days, when it's next
applied, and deletes the old one. The "Deploy cluster configuration" workflow configures the hosts after applying
Terraform, so strix normally gets the new key in the same run. If that part failed or was cancelled, or someone applied
Terraform by hand, uploads fail with an authentication error and `K3sDatastoreBackupStale` fires. Running the workflow
again fixes it.

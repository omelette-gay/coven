# 013: Run everything on strix with one local Longhorn replica, apart from what needs the home network

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-17 |
| **Related** | #270 (and [its findings](https://github.com/omelette-gay/coven/issues/270#issuecomment-7788663796)), #272 (the work), #274 (CoreDNS, a prerequisite), [ADR 011](./011-watch-alerting-with-our-own-dead-mans-switch-on-grimhilde.md), [2026-12-16 incident](../incidents/2026-12-16-loki-rustfs-scanner-failing-with-read-only-file-system.md) |

## Context

coven's two nodes are at different sites, joined by a WireGuard tunnel over the home internet connection, with a round
trip of about 25 ms. Longhorn keeps two replicas of every volume, one on each node, with best-effort data locality.

Longhorn's replication is designed for nodes on one local network. Over the tunnel it costs us on every operation:

- **Reads.** Longhorn 1.13's v1 engine takes turns reading from each replica and never prefers the local one
  (`ReadAt` in the engine's `replicator.go`). Upstream decided not to change that
  ([longhorn/longhorn#3143](https://github.com/longhorn/longhorn/issues/3143)), and data locality doesn't affect
  reads. So half of every volume's reads cross the tunnel, and a 4 KB read averages 13–14 ms instead of about 0.1 ms
  from local NVMe.
- **Writes** wait for both replicas, so they take about 31 ms.
- **Reboots.** After every reboot each volume's replica on that node is rebuilt over the tunnel. We take daily
  snapshots, checksum them, and raised the engine's replica timeout to 30 s, all to make that bearable.

#270 showed what this costs. After strix rebooted on 2026-12-07 and 2026-12-11, a walk of Loki's RustFS store from a
cold cache read one item at a time at about 13 ms each, for three to five hours, and Loki couldn't write chunks for
much of that time.

Most volumes don't gain anything from the second replica:

- **strix is already the cluster.** It runs the API server, Traefik, outbound mail and monitoring, and the cluster
  overview already says the cluster is down without it. Public traffic only comes in through strix, so a workload
  that moves to grimhilde while strix is down keeps running but nothing can reach it.
- **CNPG keeps its own copy.** Each database has an instance on each node and streams changes between them, so
  Longhorn's replica is a third copy. Today, while a node is drained, the evicted instance starts again next to its
  primary and reads its volume over the tunnel, and `rolling-reboot.yml` moves it back afterwards.
- **Only a few things need the home network:** Home Assistant (with its database) and the Matter server. The dead
  man's switch must run away from strix ([ADR 011](./011-watch-alerting-with-our-own-dead-mans-switch-on-grimhilde.md)).

Chris and Meg are happy for everything else to run on strix. strix has 67 GB of allocatable memory. Running pods
request about 30 GB on strix and 14 GB on grimhilde, and part of grimhilde's share (per-node agents, the CNPG
standbys) stays there. grimhilde is a Mac Mini with one drive and no RAID. strix's disks are in RAID 1.

Two facts about Longhorn 1.13 shape how volumes follow their pods:

- With `strict-local` data locality, Longhorn ignores CSI topology, so the PV gets no node affinity. The scheduler
  doesn't know where the volume's only replica is, and a pod scheduled on another node can't start.
- With the `volumeTopology: zonal` StorageClass parameter, Longhorn records the zone of the node the first pod is
  scheduled to, keeps every replica in that zone, and writes the zone into the PV's node affinity, so pods follow the
  volume. Each of our nodes is its own zone (`topology.kubernetes.io/zone` has the same value as `location`). It only
  applies to volumes created with it: a volume's topology can't be added or changed afterwards.

## Decision

**Keep as little as possible running over the home internet connection. Nodes at home are opt-in: only what needs the
home network, the dead man's switch, the CNPG standbys and stateless workloads that can run anywhere run there.
Everything else runs on strix. Every Longhorn volume has one replica.**

### Placement

grimhilde is tainted with `coven.omelette.gay/location=gs:NoSchedule`. Anything that doesn't tolerate the taint runs
on strix, including self-deploying apps and anything new, without having to say so. The taint is set in grimhilde's
k3s config (`node-taint` in its `host_vars`), so a rebuilt grimhilde registers with it. k3s only applies `node-taint`
when a node first registers, so Terraform (`kubernetes_node_taint` in the bootstrap stack) applies it to the existing
node and keeps it there.

Workloads say where they need to be in terms of what a node provides, using labels that already exist:

| Label | Means | Set by |
|---|---|---|
| `coven.omelette.gay/location` (and `topology.kubernetes.io/zone`, with the same value) | Which network the node is on: `gs` (home) or `xdc` (the datacentre) | Ansible inventory |
| `svccontroller.k3s.cattle.io/enablelb=true` | The node runs svclb, so public traffic comes in there | Ansible inventory, and it's what makes svclb run there |
| `node-role.kubernetes.io/control-plane=true` | The node runs the API server | k3s |

| Workload | Rule |
|---|---|
| Most things (web apps, RustFS stores, Vault, MariaDB) | None: they run on strix because of the taint |
| Home Assistant, the Matter server | Tolerate the taint, `required` affinity for `location=gs` |
| The dead man's switch | Tolerates the taint, `required` affinity for `location=gs` (as now) |
| Outbound mail | `required` affinity for `location=xdc`, for the datacentre IP |
| Traefik | `required` affinity for `enablelb` (as now). Its Service uses `externalTrafficPolicy: Local`, so it only gets traffic on nodes that run svclb |
| Game servers | `required` affinity for `enablelb`, for speed (`required` as the Factorio chart only takes a `nodeSelector`). Their Services use `externalTrafficPolicy: Cluster`, so they work from any node. Under the taint this changes nothing today, but it records why they're on strix, and it keeps them next to svclb if another node joins the datacentre zone |
| Monitoring | `required` affinity for `control-plane`. It talks to the API constantly, and has to stay on strix's side when the tunnel breaks so strix keeps alerting |
| CNPG instances | Tolerate the taint, with `podAntiAffinityType: required` on the node, so no two instances share a node and there's one in each location while there are two nodes |
| PostgreSQL restore tests (#225) | Tolerate the taint, `required` affinity for `location=gs`, to keep their load off strix. They hold a restored copy of one database for a few minutes each night, or up to a day if a test fails |
| MariaDB restore tests (#225) | Tolerate the taint, and only run at `location=gs`, to keep their load off strix. They hold a restored copy of one database for a few minutes twice a week, or up to a day if a test fails |
| Volume restore tests (#225) | Tolerate the taint, and only run at `location=gs`, to keep their load off strix. They hold a restored copy of one volume for a few minutes a month |
| CoreDNS | One replica per location, tolerating the taint (#274) |
| Stateless workloads that can run anywhere (operators, controllers, Trivy's scans) | Tolerate the taint |
| DaemonSets (Longhorn, Alloy, `loki-canary`, node-exporter) | Tolerate the taint |

Only stateless, internal workloads tolerate the taint without also needing to be at home. Nothing public-facing or
with a volume does, apart from the CNPG instances and the restore tests' scratch copies. Check what each
chart's toleration setting applies to before using it: some apply one setting to several components, which may include
one with a volume. Longhorn's components tolerate the taint (through the chart and the `taintToleration` setting)
before it's applied.

Apps no longer need an affinity to their database's primary: with the primaries on strix (see below) the taint already
keeps them together, and an app that can only run on strix gains nothing from one. Where an app has one, it's removed
when grimhilde is tainted, so an app restarted while its primary is elsewhere still starts.

### Volumes

- **New volumes** use one replica, `volumeTopology: zonal`, best-effort data locality and
  `volumeBindingMode: WaitForFirstConsumer`, with `topology.kubernetes.io/zone` added to Longhorn's
  `csi-allowed-topology-keys` setting. A volume is created where its first pod is scheduled, and the PV's node
  affinity keeps its pods there. Terraform owns this StorageClass, still called `longhorn`, instead of the Longhorn
  chart, so PVCs that name it don't change.
- **Existing volumes whose pods don't tolerate the taint** go down to one replica where they are, keeping strix's
  replica. The taint already keeps their pods on strix, so they don't need topology, and no data is copied.
- **Existing volumes whose pods tolerate the taint** (the CNPG instances, Home Assistant's config, the Matter server)
  are recreated, so they get zonal topology. A CNPG instance is rebuilt by CNPG from its primary on a new volume.
  The others are restored from their backups.
- Every PV is set to `Retain` while volumes are being changed.
- Longhorn's backups and snapshots stay as they are. The Matter server's volume joins the nightly backup, as it holds
  the Matter fabric's credentials and is on grimhilde's single drive.

### CNPG and reboots

- **Each CNPG cluster has a preferred zone** for its primary, set as a label on the cluster: `gs` for Home Assistant's
  database, so its primary stays next to Home Assistant, and `xdc` for the rest. CNPG can't prefer a node for the
  primary itself, so a job switches each primary back to its preferred zone once the instance there is ready and its
  node is schedulable, and an alert fires when a primary stays elsewhere.
- **CNPG instances stay on their own node.** While a node reboots, its instance waits, and when the node is back it
  catches up from the primary's WAL.
- **The kubelet shuts pods down gracefully when a node shuts down** (`shutdownGracePeriodByPodPriority`), stopping
  pods in priority order, with Longhorn's last so volumes outlive the pods using them. Longhorn's priority class is
  below the kubelet's critical threshold, so `shutdown-grace-period-critical-pods` alone wouldn't do this. Today the
  kubelet doesn't shut pods down at all, and they're killed by systemd in no particular order.
- **Rebooting a node becomes cordon and reboot**, with no drain. Cordoning makes CNPG switch the node's primaries
  over to the other node first, which loses no writes, and once the node is back and uncordoned the job above switches
  them back. Rebooting strix is a full outage either way, as is rebooting grimhilde for Home Assistant. Stateless pods
  that tolerate the taint start again on strix while grimhilde is cordoned. CNPG's `failoverDelay` is set long enough to cover a node
  starting up, so the operator doesn't promote a standby while the primary is still starting. With the only API
  server on strix, CNPG can't fail over while strix is down anyway.

The steps, and the order to do them in, are in #272.

## Alternatives considered

**Keep two replicas everywhere.** Every read and write keeps paying for the tunnel, and every reboot keeps rebuilding
volumes over the home upload, for redundancy most volumes don't use (see above).

**One replica only for volumes that are already pinned to a node, two for the rest.** This was our first idea. But
much of today's pinning is incidental. Most workloads that can move only move to grimhilde while strix is down, when
nothing can reach them. And CNPG instances, which do move during a reboot, don't need to. That split would keep the
tunnel in the path of most volumes for little benefit.

**One replica with `strict-local` data locality.** It keeps reads and writes local, but the scheduler can't see where
the replica is (see Context). A pod scheduled on the other node can't start until it's moved back. Zonal topology gives
the same local replica and lets the scheduler place pods correctly.

**Recreate every existing volume with zonal topology.** Longhorn can't add topology to an existing volume, so each
would have to be cloned or restored under the same name. That's the riskiest part of the change (PVs are deleted with
their claims, and Terraform replaces a PVC whose StorageClass changes), and for a volume whose pods can only run on
strix it gains nothing.

**Leave Longhorn for local volumes (k3s's local-path, or a snapshot-capable driver such as OpenEBS LocalPV or
TopoLVM).** Local-path would be faster still and simpler, but it can't take snapshots. Backing up its volumes would
then mean copying files while they're written: fine for game saves, not safe for SQLite, Vault's `file` storage or
the RustFS stores. Covering those means VolSync or similar plus a backup method for each app (Vault moving to Raft
for its snapshots, a bucket mirror for each RustFS store, the SQLite backup API for the weight tracker), each with its
own runbook and alerts. The snapshot-capable drivers need LVM or ZFS, and strix's disks are ext4 on software RAID.
Longhorn with one replica keeps one consistent backup and restore method for every volume. Its remaining costs are
the iSCSI layer and the CPU reserved for its instance managers.

**Replication between sites that doesn't wait for both sides (e.g. LINSTOR with DRBD protocol A).** It would keep a
second copy at home without slowing writes. But it's a large migration, failover would still be manual with two sites
and no third to break a tie, and few of our volumes need it.

**Pin what needs strix, without a taint.** Every public-facing workload and everything heavy on the API would need an
affinity, including in the self-deploying apps' repos, and one that's forgotten can land at home and serve every
request over the tunnel, with nothing failing to show it. Anything that moves to grimhilde while strix is drained
stays there afterwards. The taint makes the home connection the exception, so forgetting means running on strix.

**Make the taint `PreferNoSchedule`.** Workloads could then overflow to grimhilde when strix is full or drained. Once
strix was back, nothing would move them back, and a workload with a volume would stay at home for good.

**Name the taint after a role (e.g. `remote`) instead of the location.** `location=gs` says what we're avoiding: the
home internet connection. Workloads that must be at home tolerate and select the same key and value.

**Pin every workload that belongs on strix by location, to record the intent.** Under the taint these pins do
nothing, would all need changing if the layout changed, and say where rather than why. Affinities on a node's role
(`enablelb`, `control-plane`) are used instead, where they say why a workload is there.

**Keep draining nodes before rebooting them.** It's what the reboot play does today, and it's the safe choice until
the kubelet shuts pods down gracefully. But with one location's workloads unable to move to the other, the pods stop
either way, and draining means switching each primary away and back.

## Consequences

- **Reads and writes are local.** Volumes are as fast as strix's NVMe, and a walk from a cold cache like #270's takes
  minutes, not hours. Reboots don't rebuild replicas over the tunnel, so Longhorn traffic stops competing with
  everything else for the home connection.
- **No failover between nodes for volumes.** If strix's hardware fails, workloads on strix stay down until it's
  repaired or rebuilt and their volumes are restored from the off-site backups. In practice the cluster can't run
  without strix today either. The databases are the exception: the CNPG standby on grimhilde has their data up to the
  last few seconds, though nothing can promote it until strix or another control plane is back.
- **Recovering strix depends on the datastore restore.** The k3s datastore snapshot holds every Secret as it was last
  synced, including Longhorn's backup credentials, so after the datastore is restored Longhorn can restore Vault's
  volume from its backup before Vault is unsealed. The runbook in [backups and recovery](../backups-and-recovery.md)
  gains that step, and loses "Longhorn should re-replicate volumes from grimhilde".
- **Some volumes have no off-site copy, deliberately:** Prometheus, Loki and Alertmanager (by design), Postfix's spool
  (only mail not yet sent), and caches (Grist's Valkey, Trivy's server). With one replica, a disk failure loses them.
  The MariaDB databases are backed up by their operator, not by Longhorn, and Minecraft's world by its own backups.
- **grimhilde has no disk redundancy.** A disk failure there loses its volumes: the CNPG standbys (rebuilt from their
  primaries), Home Assistant's database (its primary, whose only other copy is its strix instance, as it has no CNPG
  backups), and Home Assistant's config and the Matter server's data (restored from their nightly backups).
- **A new volume's first placement is permanent.** Its pods always run in that zone afterwards, and if the zone has no
  room, they wait rather than run elsewhere. Moving a volume to the other zone means cloning or restoring it.
- **Rebooting strix is a planned outage of everything.** It nearly was already, as the API server and Traefik go
  with it. Rebooting grimhilde affects only Home Assistant, the dead man's switch, the standbys and whatever
  stateless work is running there.
- **After an unplanned failover a CNPG primary may be left outside its preferred zone**, with its apps reaching it over
  the tunnel until the instance there is back and the job switches it back. The alert fires if that doesn't happen.
- **strix has less memory to spare,** about 45 GB requested out of 67, with less left for the page cache. Watch it,
  and let more stateless workloads tolerate the taint if it gets tight.
- **Some settings exist only because of the tunnel** (the 30 s replica timeout, checksums on new snapshots, the drain
  policy, the reboot play's wait for healthy volumes). They're reviewed as part of #272: the replica timeout and
  checksums go back to Longhorn's defaults. The daily snapshot job goes too: it was there so that rebuilds over the tunnel only copied what had changed. It was also the only point-in-time
  copy of the volumes without off-site backups, but those are ones we can lose (metrics, logs, Valkey, the mail
  queue, Trivy's database) or that have backups of their own (the CNPG instances, Minecraft's world), so that isn't
  worth the space its snapshots hold on to.
- **Adding a workload that must run at home** needs a toleration as well as the affinity, or it won't schedule.
- **A third node needs only labels, not changes to workloads.** Another node in the datacentre would have no taint and
  share strix's work, and zonal volumes could move between the two over the local network. A second ingress node gets
  `enablelb`. Another node at home gets `location=gs` and the taint. A highly available control plane would mean
  revisiting monitoring's affinity and CNPG's `failoverDelay`.

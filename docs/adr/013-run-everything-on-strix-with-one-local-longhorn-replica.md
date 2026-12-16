# 013: Run everything on strix with one local Longhorn replica, apart from what needs the home network

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-16 |
| **Related** | #270 (and [its findings](https://github.com/omelette-gay/coven/issues/270#issuecomment-7788663796)), #272 (the work), [ADR 011](./011-watch-alerting-with-our-own-dead-mans-switch-on-grimhilde.md), [2026-12-16 incident](../incidents/2026-12-16-loki-rustfs-scanner-failing-with-read-only-file-system.md) |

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
- **Only a few things need the home network:** Home Assistant and the Matter server. The dead man's switch must run
  away from strix ([ADR 011](./011-watch-alerting-with-our-own-dead-mans-switch-on-grimhilde.md)).

Chris and Meg are happy for everything else to run on strix. strix has 67 GB of allocatable memory. Running pods
request about 30 GB on strix and 14 GB on grimhilde, and part of grimhilde's share (per-node agents, the CNPG
standbys) stays there.

## Decision

**strix runs everything by default. grimhilde runs only what needs the home network, the dead man's switch, the CNPG
standbys, and jobs with no volume that can run anywhere. Every Longhorn volume has one replica, on the node that uses
it (`strict-local` data locality).**

- **grimhilde is tainted** with `coven.omelette.gay/location=gs:NoSchedule`, so strix is where anything goes unless
  it says otherwise. This also covers self-deploying apps and anything new, which would otherwise need to remember a
  node selector. Workloads that must run at home tolerate the taint and select `location=gs` as now. Workloads that
  can run on either node (jobs such as Trivy's scans, and DaemonSets) only tolerate it. The taint is applied by
  Terraform (`kubernetes_node_taint` in the bootstrap stack), because k3s only applies `node-taint` when a node first
  registers. The `location` labels stay where they are, set by Ansible.
- **Longhorn's defaults change** to one replica with `strict-local` data locality, and existing volumes are moved to
  one replica, keeping the replica on the node that uses the volume. Longhorn's components tolerate the taint (through
  the chart and the `taintToleration` setting) before it's applied.
- **CNPG instances stay on their own node** (`podAntiAffinityType: required`). While a node reboots, its instance
  waits, and when the node is back it catches up from the primary's WAL. `rolling-reboot.yml` switches each primary
  back to strix afterwards, as CNPG can't prefer a node for the primary itself.
- **Longhorn's backups and snapshots stay as they are.** Nothing changes in how volumes are backed up or restored.

The steps, and the order to do them in, are in #272.

## Alternatives considered

**Keep two replicas everywhere.** Every read and write keeps paying for the tunnel, and every reboot keeps rebuilding
volumes over the home upload, for redundancy most volumes don't use (see above).

**One replica only for volumes that are already pinned to a node, two for the rest.** This was our first idea. But
much of today's pinning is incidental. Most workloads that can move only move to grimhilde while strix is down, when
nothing can reach them. And CNPG instances, which do move during a reboot, don't need to. That split would keep the
tunnel in the path of most volumes for little benefit.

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

**Pin each workload to strix with node selectors, without a taint.** That needs a change to every chart and app,
including the self-deploying apps' repos, and anything that forgets lands on either node. The taint makes strix the
default and grimhilde something each workload opts in to.

**Make the taint `PreferNoSchedule`.** Workloads could then overflow to grimhilde when strix is full or drained. But a
workload with a `strict-local` volume can't follow, and a workload without one gains nothing from running on
grimhilde while strix is down. Once strix was back, nothing would move them back either.

## Consequences

- **Reads and writes are local.** Volumes are as fast as strix's NVMe, and a walk from a cold cache like #270's takes
  minutes, not hours. Reboots don't rebuild replicas over the tunnel, so Longhorn traffic stops competing with
  everything else for the home connection.
- **No failover between nodes for volumes.** If strix's hardware fails, workloads on strix stay down until it's
  repaired or rebuilt and their volumes are restored from the off-site backups, which run twice a day. In practice the
  cluster can't run without strix today either. The databases are the exception: the CNPG standby on grimhilde has
  their data up to the last few seconds.
- **Disk redundancy depends on the node.** strix's Longhorn disk is on RAID 1. grimhilde's metrics show one NVMe
  drive, so a disk failure there loses its volumes: the CNPG standbys (rebuilt from their primaries), and Home
  Assistant's config and the Matter server's data (restored from backup, if backed up).
- **Rebooting strix is a planned outage of everything.** It nearly was already, as the API server and Traefik go
  with it. Rebooting grimhilde affects only Home Assistant, the dead man's switch and the standbys.
- **The scheduler doesn't know where a `strict-local` volume's replica is.** With the taint, only pods that tolerate
  it can be scheduled on the wrong node. A pod that is can't attach its volume and stays `ContainerCreating` until
  deleted, with no data lost. #272 checks whether Longhorn can prevent this.
- **After an unplanned failover a CNPG primary may be left on grimhilde**, with apps on strix reaching it over the
  tunnel until it's switched back. We'll need an alert for that.
- **strix has less memory to spare,** about 45 GB requested out of 67, with less left for the page cache. Watch it,
  and move things that can run anywhere to grimhilde if it gets tight.
- **Some settings exist only because of the tunnel** (the 30 s replica timeout, checksums on new snapshots, the daily
  snapshot job, the drain policy, the reboot play's wait for healthy volumes). They're reviewed as part of #272.
- **Adding a workload that must run at home** needs a toleration as well as the node selector, or it won't schedule.

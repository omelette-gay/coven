# Loki's RustFS scanner failing on every cycle with "Read-only file system", with no alert

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-16 (time not recorded), by Chris while reviewing alerts for [#229](https://github.com/omelette-gay/coven/issues/229). No alert fired |
| **Impact started** | Unknown. The earliest error in Loki is 2026-11-30 00:42 UTC, but RustFS only logged to stdout from 2026-11-27, so it could be earlier |
| **Resolved** | 2026-12-20 20:13 UTC, when Loki's scanner first completed a cycle. The read-only fault itself was fixed on 2026-12-16 15:12 |
| **Severity** | Minor (Loki is writing chunks normally, and only the scanner's usage statistics are affected) |
| **Alerts** | None fired. `RustfsScannerFailuresDetected` should have, but uses a metric that doesn't exist |

## Summary

The RustFS scanner behind Loki (`loki-rustfs` in `monitoring`) has failed on every cycle, about once every 9 seconds,
with `Io error: Read-only file system (os error 30)` when loading `loki-chunks/.usage-cache.bin`. The other five RustFS
instances are unaffected. We first suspected that the Longhorn volume had been remounted read-only, but it hadn't: the
volume is read-write and healthy. RustFS 1.0.7 spools scanner checkpoints larger than 1 MiB to a temporary file in
`/tmp` when it restores them. The upstream Helm chart (1.0.7) runs the container with a read-only root filesystem and
gives it no writable `/tmp`, so the spool fails. Only Loki's checkpoint is big enough (207 MB, against about 2 KB for
the other stores). RustFS already knows about this ([rustfs/rustfs#9672](https://github.com/rustfs/rustfs/issues/9672)),
and fixed the chart on `main` ([#9687](https://github.com/rustfs/rustfs/pull/9687)), but no released chart has the fix
yet. We gave every RustFS pod an `emptyDir` at `/tmp` ([#269](https://github.com/omelette-gay/coven/pull/269)), which
fixed it on a copy of the volume and then on the live store (deployed 2026-12-16 15:12).

That fixed the failures, but the scanner still didn't do its job: every cycle stopped at the scanner's 30-minute
time limit, and the next started again from the beginning, so the bucket was never fully scanned. A cycle that stops
at the limit isn't a failure, so nothing alerted on this either
([#294](https://github.com/omelette-gay/coven/issues/294)). Two things held it back. Longhorn's devices report
themselves as rotational, so RustFS limited the scanner to 100 disk operations a second
([#320](https://github.com/omelette-gay/coven/pull/320)). Then the scanner's idle-mode sleeps took about 87% of each
cycle ([#322](https://github.com/omelette-gay/coven/pull/322)). `loki-chunks` is one folder of about 450,000 stream
folders that Loki writes to all the time, so a cycle can't resume where the last one stopped and has to cover the whole
bucket at once. With both fixed, a full scan of about 1.07 million folders and 590,000 objects takes about 16
minutes.

While checking the impact we also found a separate fault: after a reboot of strix on 2026-12-11, the same volume was
slow for five hours and Loki couldn't write to it. No logs were lost, and the cause isn't known
([#270](https://github.com/omelette-gay/coven/issues/270)).

## Impact

- **The scanner couldn't persist usage data for `loki-chunks`** until 2026-12-20. `rustfs_scanner_bucket_failure_debt`
  was 1 for that bucket until the first cycle completed. We haven't established whether this affects
  anything beyond usage statistics (such as lifecycle, healing or capacity reporting). Chunk reads and writes aren't
  affected.
- **Loki is writing chunks normally now.** In the hour before 2026-12-16 11:40 UTC it flushed 1,283 chunks, and every
  S3 `PutObject` to RustFS returned 200.
- **Loki's writes to RustFS failed for about five hours on 2026-12-11**, after strix was rebooted. See
  [What happened on 2026-12-11](#what-happened-on-2026-12-11). Between about 12:10 and 17:05 UTC there were 170
  `PutObject` 500s and 179 chunk flush failures, and Loki restarted once from a failed start. It wasn't caused by the
  scanner error. **No logs were lost**, apart from what wasn't running: see
  [Were any logs lost on 2026-12-11?](#were-any-logs-lost-on-2026-12-11).
- **About 1.2 million log lines were discarded on 2026-12-09**, at about 22:50 UTC. This was expected: the Alloy
  change in [#234](https://github.com/omelette-gay/coven/pull/234) restarted every Alloy with no saved read positions,
  so each re-read its logs from the start, and Loki refused the old entries (`too_far_behind`, `rate_limited` and
  `greater_than_max_sample_age`). #234 warned of this. They were logs Loki already had. It isn't related to this
  incident.
- No other Longhorn volume is read-only, and all of them report `healthy`.
- **`loki-rustfs-data` has no backup, deliberately.** Losing the stored logs in a full cluster rebuild is acceptable,
  and the volume is replicated across both nodes by Longhorn.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-11-26 | RustFS 1.0.7 and its Helm chart 1.0.7 are released. The chart has a read-only root filesystem and no `/tmp` volume |
| 2026-11-27 | [#173](https://github.com/omelette-gay/coven/pull/173) makes every RustFS log to stdout, so its logs reach Loki from here |
| 2026-11-29 | Upstream merges [#9687](https://github.com/rustfs/rustfs/pull/9687), adding a `/tmp` volume to the chart on `main`. It closes [#9672](https://github.com/rustfs/rustfs/issues/9672). No stable chart release includes it yet |
| 2026-11-30 00:34 | `loki-rustfs` rolls from RustFS 1.0.6 to 1.0.7 (a new ReplicaSet) |
| 2026-11-30 00:38 | The 1.0.7 scanner starts writing a paged usage cache (`.usage-cache.bin.pages`) for `loki-chunks`, creating 73 page directories by 00:41 |
| 2026-11-30 00:41:52 | The last successful write of `loki-chunks`' usage cache. Nothing under it has been written since |
| 2026-11-30 00:42 | First "Read-only file system" error in Loki, from `loki-rustfs-758b9c5f76-glsnh` |
| 2026-12-06 00:37 | Earliest RustFS metrics in Prometheus (all instances, so this is when scraping began). `loki-rustfs` is already failing |
| 2026-12-09 18:42 | #231 merges: Loki and its RustFS are pinned to strix |
| 2026-12-09 ~20:56–21:30 | RustFS logs I/O queue congestion (81% of its permits) and 162 slow-disk warnings while Loki runs a 7-day `bytes_over_time` query over every namespace. Chunk reads for that query fail, and nothing else does |
| 2026-12-09 22:41 | [#234](https://github.com/omelette-gay/coven/pull/234) merges |
| 2026-12-09 22:50 | Every Alloy restarts with no saved positions and re-reads its logs. Loki discards about 1.2 million lines. Expected, and no logs are missing |
| 2026-12-11 12:05 | strix is rebooted by `rolling-reboot.yml` |
| 2026-12-11 12:09:49 | The new `loki-rustfs` pod starts. Within 20 seconds, operations on its only disk take over 5 seconds, its health check times out and it marks `/data` faulty |
| 2026-12-11 12:11–12:13 | RustFS answers 503 and times out. Loki fails to start (`init compactor… DeleteObject 503`, then `ListObjectsV2 context deadline exceeded`) and restarts. Pushes return `500 empty ring` while it's down |
| 2026-12-11 12:14 | Chunk flushes to RustFS start failing |
| 2026-12-11 ~12:15–17:05 | RustFS keeps logging slow and faulty disk operations (800–1,900 per 30 minutes at first, then fewer). Flush failures fall from about 50 per 30 minutes to a few |
| 2026-12-11 ~17:05 | The last slow-disk warning. Nothing visible changed to end it |
| 2026-12-16 | Found during the #229 alert review. About 9,300 failed scanner cycles in the previous day |
| 2026-12-16 12:55 | The volume is cloned. RustFS 1.0.7 on the clone fails the same way, so the fault is in the data and not the live pod |
| 2026-12-16 13:01 | RustFS 1.0.6 on a fresh clone loads the same data without error |
| 2026-12-16 13:17 | The 1.1.0-preview.1 binary (run from the GitHub release, as it has no image) fails the same way |
| 2026-12-16 13:28 | `strace` on the clone shows the failing call: `open("/tmp", O_TMPFILE)` returns `EROFS` |
| 2026-12-16 14:29 | RustFS 1.0.7 on a fresh clone with an `emptyDir` at `/tmp`: the cache loads and is rewritten, and the scanner stops failing |
| 2026-12-16 15:09 | [#269](https://github.com/omelette-gay/coven/pull/269) merges. The `loki-rustfs` pod is recreated at 15:12 with a `/tmp` volume, and shows no "Read-only file system" errors and 0 failed cycles in its first minutes |
| 2026-12-16 16:39 | 87 minutes after the restart: the scanner is on cycle 32354 (it was stuck on 32352), with 0 failed cycles in the last hour and no read-only errors. `rustfs_scanner_bucket_failure_debt` is reported again, at 1, because the first full sweep of `loki-chunks` hasn't finished. The disk is occasionally slow (2 drive timeouts in the hour), which interrupted the scan three times |
| 2026-12-18 | The read-only fault is confirmed fixed: no failed cycles in the last day, no "Read-only file system" lines in 24 hours and no flush failures. But no cycle has completed since the restart: every one stops at the 30-minute limit (`reason="runtime"`) after about 46,000–53,000 of roughly 422,000 folders, and the failure debt is still 1. [#293](https://github.com/omelette-gay/coven/pull/293) adds `RustfsScannerNotCompleting` for this, and [#294](https://github.com/omelette-gay/coven/issues/294) tracks the fix |
| 2026-12-19 | After [#272](https://github.com/omelette-gay/coven/issues/272), Loki's volume has one replica on strix, but cycles still stop at the limit, after about 54,000 folders. The scanner spends about 72% of each cycle waiting on its per-disk I/O budget and 11% in throttle sleeps, while the volume's device is 3% busy. RustFS sets the budget from the device's `rotational` flag (100 operations/s if rotational, 4000 if flash), and Longhorn's iSCSI devices always report rotational ([longhorn/longhorn#14481](https://github.com/longhorn/longhorn/issues/14481)), although they're on NVMe. The `object-store` module sets RustFS's flash budget explicitly |
| 2026-12-20 | With the flash budget, cycles get through 465,000–485,000 folders, about nine times as many, but every one still stops at the limit. The scanner now spends about 87% of each cycle in its idle-mode sleeps. The budget waited about 115 seconds in all since the 2026-12-19 restart. `loki-chunks/fake` has about 450,900 subfolders and Loki writes to it all the time, so a cycle doesn't resume where the last one stopped. The `object-store` module turns idle mode off for every store (`RUSTFS_SCANNER_IDLE_MODE=false`) |
| 2026-12-20 19:41 | [#322](https://github.com/omelette-gay/coven/pull/322) deploys, restarting every RustFS pod with idle mode off. The first cycle walks all of `loki-chunks` in 878 seconds but ends without completing coverage ("saved bucket progress before completing coverage") |
| 2026-12-20 20:13 | The next cycle completes, in 985 seconds, covering about 1,069,000 folders and 592,000 objects. The failure debt goes to 0 and `RustfsScannerNotCompleting` clears. Cycles keep completing about every 16 minutes. Loki's store uses about 0.17 CPU cores on average (peak 0.29, against 0.11 before), the disks stay under 2% busy, and Loki's S3 and push latency don't get worse |

## What happened on 2026-12-11

This is a separate fault from the scanner error, found while checking the incident's impact. We know what happened but
not why.

- After the reboot, the new `loki-rustfs` pod's only disk (`/data`, the Longhorn volume) was slow from the moment it
  started. RustFS gave each operation 5 seconds, marked the disk faulty when `read_version` and `delete` calls took
  longer, and then failed requests with `InsufficientReadQuorum`, as it has a single drive and no redundancy
  (`storage_class_zero_redundancy`).
- Longhorn reported the volume `healthy` the whole time (healthy from 09:45), and `longhorn_volume_robustness` shows no
  degraded or rebuilding period from 12:15, though the metric has a gap from the node rebooting until then. The host's
  RAID (`md0` and `md1`) shows no resync and no failed disks. No WireGuard, Longhorn or disk alert fired. Loki's write
  latency to the volume was about 25 ms before and after the reboot (a sampled average, so it wouldn't show brief
  stalls).
- The iSCSI attachment is local (strix to its own Longhorn engine), but the engine writes to both replicas
  synchronously, and the one on grimhilde is reached over the WireGuard tunnel. A slow tunnel would slow writes even
  when the volume is healthy, because Longhorn only drops a replica after its timeout (we haven't checked the setting).
  We haven't shown this is what happened, and it wouldn't explain slow reads.
- **RustFS's own drive metrics saw it.** `rustfs_system_drive_timeout_errors_total` rose by 100–340 per 10 minutes
  from 12:19 to 17:09, and was zero for the other five stores over seven days. Loki's store had two small blips
  outside that: 2 at 09:39 on 2026-12-11, which matches a five-minute `degraded` state in Longhorn's robustness metric
  (09:40–09:45), and 1 at 15:19 on 2026-12-16 after the fix's restart. That points at the volume's replication, but
  it's one data point. `rustfs_system_drive_health` only dropped for single five-minute samples (12:35 and 14:05), so
  it's the wrong thing to alert on.
- **It happens again on a restart.** After the 2026-12-16 restart, RustFS logged 11 slow-disk warnings, one disk
  timeout (15:18, which interrupted a scan of `loki-chunks`: "retained unfinished work"), and a scanner journal write
  that timed out on a lock. Loki's writes were fine. It's the same pattern at a much smaller scale.
- **A possible contributor:** the scanner error makes RustFS restart its walk of `loki-chunks` every nine seconds. After
  a reboot the page cache is cold, so each walk of the very wide `fake/` directory reads from the volume. We haven't
  tested this. `loki-chunks/fake` has about 422,000 subfolders, and the scanner warns about it. It's one reason to
  watch whether a restart behaves differently now that the scanner is fixed.
- **On 2026-12-09 the same symptom appeared at a smaller scale:** the slow-disk warnings (162 of them) came while Loki
  ran a 7-day `bytes_over_time` query over all namespaces, which reads every chunk. RustFS logged its I/O queue at 81%.
  Only reads for that query failed. It suggests this volume has a throughput limit, which a cold start or a large query
  can reach.

### Were any logs lost on 2026-12-11?

No, as far as we can tell. We checked each place logs could be lost:

- **Alloy dropped nothing.** `loki_write_dropped_entries_total` was 0 on both Alloy pods all day. They retried 22 batches
  in the 12:15 window, once Loki was back, and none after that.
- **Alloy caught up.** Loki received 142,808 lines in the 12:15 window, against about 47,000 in every other 15-minute
  window that day, so the backlog from the restart arrived in one go. Ingestion then stayed at the normal rate through
  the failing period (12:30–17:05).
- **Failed flushes were retried until they worked.** Chunks held in memory stayed flat at about 710 the whole day, so
  nothing piled up. Flush requests ran a little above flushes in 12:30–13:30 (713 against 653, and 813 against 762),
  which is the retries. `loki-0` didn't restart after 12:12, so no unflushed chunks were lost with it.
- **The canary agrees.** Between 12:30 and 17:30, both canaries have every one of their 18,060 entries in Loki (60 a
  minute for 301 minutes). The 53 entries it counted missing at about 12:15 were in the reboot window.
- **The reboot window itself:** the node's journal has no lines from 12:07 to 12:08 and a burst of 7,365 at 12:09, which
  is the machine being off and then booting, so there was nothing to lose. The canary doesn't buffer, so its own gap
  (about 8 minutes, 12:06–12:14) is its test entries and not real logs.
- **What we can't rule out:** the last minute or so of logs from pods on strix as they were shut down. The old
  `loki-rustfs` pod's last line in Loki is 12:05:02, and the journal carried on to about 12:06. That is the gap the
  logging README describes (Alloy saves its position when it reads, not when Loki accepts).

## Root cause

RustFS 1.0.7 restores scanner checkpoints larger than 1 MiB through a temporary file in `/tmp`, and our pods have no
writable `/tmp`. Upstream describes it the same way in [#9687](https://github.com/rustfs/rustfs/pull/9687): "RustFS
spools scanner checkpoints larger than 1 MiB to a temporary file during restore. The chart left `/tmp` on the
read-only root filesystem, so a large bucket could prevent an entire usage snapshot from being published."

- **The read-only root comes from the upstream chart, not from us.** Chart 1.0.7's `values.yaml` sets
  `containerSecurityContext.readOnlyRootFilesystem: true`, and `tfmodules/object-store` doesn't override it. The chart
  provides a writable volume for logs (`/logs`, which we turn off with `obs_log_directory = ""`) but none for `/tmp`.
- **Why only Loki.** `loki-chunks`' usage checkpoint is 207 MB (it holds 22 retained old versions), against about 2 KB
  for the other five stores' buckets, so only it goes over 1 MiB. It is also the only one with a
  `.usage-cache.bin.pages` directory (the paged layout) and a very wide `fake/` directory (14.7 MB of directory
  entries), and the volume is the oldest (created 2026-06-13).
- **Why it started on 2026-11-30.** That is when `loki-rustfs` moved to 1.0.7. The paged cache was created at
  00:38–00:41, the last successful cache write was at 00:41:52, and the first error came 37 seconds later. RustFS 1.0.6
  loads the same data without error, so presumably it doesn't spool (we haven't checked).
- **Why it never recovers.** In 1.0.7's `persistence.rs`, loading the cache retries five times and then fails. It only
  rebuilds the cache for errors it recognises as "missing" or "corrupt", and treats `EROFS` as retryable, so the
  scanner fails on every cycle and never rebuilds it.
- **The other five stores will hit this too** if a checkpoint ever passes 1 MiB (which a bucket with many objects
  will), so the fix should cover all of them.

### Evidence

We traced the process on a clone of the volume. An ephemeral container with only `SYS_PTRACE` attached `strace` to all
of the RustFS threads for 50 seconds. Of 423 failed syscalls, the only `EROFS` was this one, five times (the five
retries of one cache load):

```
open("/tmp", O_RDWR|O_LARGEFILE|O_CLOEXEC|O_TMPFILE, 0666) = -1 EROFS (Read-only file system)
```

We then recreated the clone with RustFS 1.0.7, the real config and one change, an `emptyDir` at `/tmp`.
Within 90 seconds of the pod becoming ready, there were no `Read-only file system` or cache-load errors, `loki-chunks`'
cache files had been rewritten, and the scanner metrics showed 0 failed cycles and 0 failed bucket scans on cycle
32352 (the cycle the live store is stuck on). The full scan hadn't finished, as a bucket this size can take days, so we
stopped the test there, with no failures in that time.

### What it wasn't

- **Not the volume.** It is mounted `rw` on the host and inside the container (`/dev/longhorn/pvc-af6d3aa2… /data ext4
  rw`). Its ext4 filesystem is `clean`, with `Errors behavior: Continue`, so the kernel wouldn't have remounted it
  read-only. strix's kernel log has no EXT4 errors, read-only remounts or I/O errors around 2026-11-30 00:34–00:45 or
  2026-12-11 12:05–19:00, and Longhorn reports the volume `healthy` with both replicas running. The
  `remountRequestedAt` on the Longhorn volume (2026-12-07 21:46) is the strix reboot that day.
- **Not a large object.** On an empty RustFS 1.0.7 with the chart's read-only root and no `/tmp` volume, uploads of 1,
  4, 16, 64 and 256 MiB all succeeded and read back correctly. It's the scanner's checkpoint that is large, not the
  user's objects.
- **Not fixed in 1.1.0-preview.1's binary.** The preview has no container image, so we ran its official musl binary
  (checked against the release's SHA-256) on a clone. It failed the same way, as the fix is in the chart, not the
  binary. The preview's chart templates do include the `/tmp` volume.
- **Not [rustfs/rustfs#9552](https://github.com/rustfs/rustfs/pull/9552)**, which we suspected because it changed how
  the scanner walks wide directories and persists its checkpoint. Upstream's account attributes this to the chart.

## How we found it

Prometheus (through the API service proxy, with no port-forward):

```promql
increase(rustfs_scanner_failed_cycles_total[1d])      # loki-rustfs ~9,300; every other instance 0
rustfs_scanner_bucket_failure_debt                    # loki-rustfs 1; every other instance 0
increase(loki_s3_request_duration_seconds_count{operation="S3.PutObject",status_code="500"}[1h])
increase(loki_ingester_chunks_flush_failures_total[1h])
increase(loki_discarded_samples_total[1h])
```

The scanner's log lines, which are in Loki and in `kubectl logs` (rotated, so only the last few hours):

```logql
{namespace="monitoring", pod=~"loki-rustfs.*"} |= "Read-only file system"
```

To check the volume without SSH, in the `longhorn-csi-plugin` pod on the node:

```shell
kubectl -n longhorn-system exec <csi-plugin-pod> -c longhorn-csi-plugin -- grep <pvc-id> /proc/self/mountinfo
kubectl -n longhorn-system exec <csi-plugin-pod> -c longhorn-csi-plugin -- dumpe2fs -h /dev/longhorn/<pvc-id>
```

To reproduce safely, clone the PVC (it must be in the same namespace) with a single-replica, `strict-local` storage
class, so the copy stays on one node, and run a scratch pod against it. To find the failing call, add an ephemeral
container sharing the process namespace. It needs to run as root with `SYS_PTRACE`, which needs a custom profile when
the pod runs as a non-root user:

```shell
kubectl -n monitoring debug <scratch-pod> -c strace --image=alpine:3 --target=rustfs --custom=<profile.json> -- \
  sh -c 'apk add -q strace; args=""; for t in $(ls /proc/1/task); do args="$args -p $t"; done;
         timeout 50 strace -f -e status=failed -s 200 -o /tmp/s.out $args; grep EROFS /tmp/s.out'
```

`strace -p 1` alone attaches only to the main thread, so every thread ID has to be listed.

What didn't work, and why:

- `longhorn_volume_file_system_read_only` doesn't exist in this Longhorn version, so it can't tell us whether a volume
  is read-only.
- `node_filesystem_readonly` has no series for Longhorn volumes, only for `tmpfs` and `ramfs` mounts.
- The kubelet rotates the RustFS logs within about two days, because the scanner logs about six lines every nine
  seconds, so `kubectl logs` can't show when it started. Loki can, but a 30-day search for the earliest line took
  several minutes.
- Debug logging on the scanner and storage code didn't name the failing operation.
- `strace -k` gave only three unresolved frames, because the 1.0.7 release binary is stripped.

## Resolution

1. Done: an `emptyDir` at `/tmp`, the same as upstream's with no size limit, on every RustFS store, through the chart's
   `extraVolumes` and `extraVolumeMounts` in `tfmodules/object-store/main.tf`
   ([#269](https://github.com/omelette-gay/coven/pull/269)). It wasn't tried in the testlab first. The same change was
   validated on a clone of Loki's volume. It restarted each RustFS pod.
2. Done: checked it's fixed on `loki-rustfs` (see [Verifying the fix](#verifying-the-fix)), on 2026-12-18.
3. Done: make the scanner complete a cycle ([#294](https://github.com/omelette-gay/coven/issues/294)).
   [#272](https://github.com/omelette-gay/coven/issues/272) moved the volume to one local replica on strix, which
   wasn't enough by itself. The `object-store` module now sets RustFS's flash disk I/O budget, as Longhorn's devices
   report themselves as rotational ([#320](https://github.com/omelette-gay/coven/pull/320)), and turns off the
   scanner's idle-mode sleeps ([#322](https://github.com/omelette-gay/coven/pull/322)), for every store. The first
   cycle completed on 2026-12-20 at 20:13.
4. Once a stable chart release includes [#9687](https://github.com/rustfs/rustfs/pull/9687), remove our volume
   ([#268](https://github.com/omelette-gay/coven/issues/268)). Nothing breaks if it's forgotten: the chart's helper
   skips its own `/tmp` volume when `extraVolumeMounts` already mounts one.

### Verifying the fix

The read-only fault is fixed when these hold, as they did on 2026-12-18. Read-only; the queries use the Prometheus
service proxy, so no port-forward is needed:

```shell
P=/api/v1/namespaces/monitoring/services/kube-prometheus-kube-prome-prometheus:9090/proxy/api/v1/query
kubectl get --raw "$P?query=increase(rustfs_scanner_failed_cycles_total%7Bservice_name%3D%22loki-rustfs%22%7D%5B1d%5D)"
kubectl get --raw "$P?query=rustfs_scanner_current_cycle%7Bservice_name%3D%22loki-rustfs%22%7D"
kubectl get --raw "$P?query=increase(loki_ingester_chunks_flush_failures_total%5B1h%5D)"
kubectl logs -n monitoring deploy/loki-rustfs --since=24h | grep -c "Read-only file system"
```

- No failed cycles in the last day, and `rustfs_scanner_current_cycle` keeps advancing (it was stuck on 32352 until
  the fix).
- No `Read-only file system` lines in the log.
- Loki is still writing: no flush failures.

We expected the scanner to finish a full sweep within hours, spread over several cycles, and the failure debt to go
to 0. It didn't: each cycle stopped at the time limit and the next started again from the beginning, so the debt
couldn't clear. The scanner is working when cycles complete:

```shell
kubectl get --raw "$P?query=rustfs_scanner_completed_cycles%7Bservice_name%3D%22loki-rustfs%22%7D"
kubectl get --raw "$P?query=rustfs_scanner_bucket_failure_debt%7Bservice_name%3D%22loki-rustfs%22%7D"
kubectl get --raw "$P?query=sum%20by%20(reason)%20(increase(rustfs_scanner_partial_cycles_by_reason_total%7Bservice_name%3D%22loki-rustfs%22%7D%5B1d%5D))"
```

That's when `RustfsScannerNotCompleting` clears for `loki-rustfs`, `rustfs_scanner_completed_cycles` goes above 0 and
the failure debt reaches 0, as it did on 2026-12-20 at 20:13.

## Lessons

- **Went well:** cloning the volume let us reproduce, compare versions and trace the failing call with no risk to the
  live logs, and the clone took about two minutes. An ephemeral container with `strace` found the failing call when
  logs and source reading didn't.
- **Didn't go well:** nothing alerted. The scanner has failed for at least 16 days. See the follow-up actions.
- **Didn't go well:** we assumed from the error text that a Longhorn volume had gone read-only, and had no metric to
  check it with. Checking the mount directly settled it quickly.
- **Didn't go well:** we dropped the "writing outside `/data`" idea early, because the other five stores run the same
  spec without error. They never load a checkpoint big enough to need the temporary file.
- **Didn't go well:** our searches of RustFS's tracker for `Read-only file system` and `usage-cache` missed #9672,
  whose title says "writable /tmp". Searching the chart's history for `/tmp` would have found the fix much sooner.
- **Got lucky:** Loki kept the unflushed chunks in memory through five hours of failed writes without restarting. A
  restart in that window could have lost them, depending on whether Loki's write-ahead log is on (we haven't checked).
- **Didn't go well:** fixing the error didn't make the scanner work. We checked that cycles stopped failing, but not
  that they completed, and a cycle that stops at its time limit isn't counted as a failure, so nothing alerted on it
  for two more days.
- **Went well:** RustFS's scanner metrics showed what held each cycle back (`disk_io_budget_wait_seconds`, then
  `last_cycle_throttle_sleep_duration_seconds`), so each fix was a single setting.
- **Didn't go well:** we took the scanner's subfolder warning (about 422,000 in `loki-chunks/fake`) as the size of the
  bucket. A full scan is about 1.07 million folders, so cycles that got through 485,000 looked nearly done when they
  weren't.
- **Went well:** checking the impact turned up two other events (2026-12-09 and 2026-12-11). One was explained by a PR
  that predicted it, and the other is a separate fault that needs its own follow-up.

## Follow-up actions

A ticked item is done, decided, or has an owner elsewhere (the link says where). An unticked one still needs work here.

Fix:

- [x] Add a `/tmp` volume to every RustFS store ([#269](https://github.com/omelette-gay/coven/pull/269), deployed
  2026-12-16 15:12).
- [x] [Verify the fix](#verifying-the-fix) (done 2026-12-18).
- [x] Make Loki's scanner complete a cycle ([#294](https://github.com/omelette-gay/coven/issues/294): fixed by
  [#320](https://github.com/omelette-gay/coven/pull/320) and [#322](https://github.com/omelette-gay/coven/pull/322),
  first completed 2026-12-20 20:13).
- [x] Remove the workaround once the chart includes #9687 ([#268](https://github.com/omelette-gay/coven/issues/268)).

Monitoring gaps, all tracked in [#229](https://github.com/omelette-gay/coven/issues/229) (see
[this comment](https://github.com/omelette-gay/coven/issues/229#issuecomment-7776402378) for the details):

- [x] `RustfsScannerFailuresDetected` uses `rustfs_scanner_failures_total`, which doesn't exist.
  [#282](https://github.com/omelette-gay/coven/pull/282) rewrote it to fire on any increase in
  `rustfs_scanner_failed_cycles_total` over 30 minutes.
- [x] #229's plan had an alert on `longhorn_volume_file_system_read_only`, which doesn't exist on coven. It was dropped,
  as this incident wasn't a read-only volume.
- [x] Nothing alerted on Loki's write failures on 2026-12-11. [#282](https://github.com/omelette-gay/coven/pull/282)
  added two alerts, and [#291](https://github.com/omelette-gay/coven/pull/291) groups them with Loki's other alerts:
  - `RustfsDriveTimeouts`: `increase(rustfs_system_drive_timeout_errors_total[10m]) >= 5` for 15 minutes. It's zero
    for the other five stores over seven days, ignores the blips, and catches the five-hour episode about 15 minutes
    in.
  - `LokiFlushFailing`: `increase(loki_ingester_chunks_flush_failures_total[1h]) >= 5` for 15 minutes. There were no
    other flush failures in seven days.
- [x] No alert on `loki_discarded_samples_total`, deliberately. It counts `rate_limited` entries that Alloy retries
  successfully, and the refusals that lose logs are the entries `AlloyDroppingLogs` counts. Since #234 keeps Alloy's
  positions, a replay burst like the one on 2026-12-09 isn't expected again, so `AlloyDroppingLogs` firing means
  something is wrong.
- [x] Check whether any logs were lost during the 2026-12-11 failures. None were (see
  [Were any logs lost on 2026-12-11?](#were-any-logs-lost-on-2026-12-11)).
- [x] The kubelet's log rotation hid when the scanner fault started. We won't change RustFS's log level: it's already
  `warn`, so these were real errors, and the fix removes them.
- [x] Nothing alerts when the scanner never completes a cycle. A `rustfs_scanner_bucket_failure_debt` backstop can't
  work, as the debt only clears when a cycle completes, so
  [#293](https://github.com/omelette-gay/coven/pull/293) adds `RustfsScannerNotCompleting` instead: no completed
  cycle in 6 hours.

Tracked elsewhere:

- [x] Find why RustFS's disk was slow for five hours after the 2026-12-11 reboot, and why it recovered:
  [#270](https://github.com/omelette-gay/coven/issues/270). It happened again, mildly, after the 2026-12-16 restart.
  #270 found that Longhorn reads every other block from the replica across the WireGuard tunnel, which led to
  ADR 013 ([#273](https://github.com/omelette-gay/coven/pull/273)) and
  [#272](https://github.com/omelette-gay/coven/issues/272).

Cleanup of what we made to investigate this (scratch pods, the cloned PVC and the `longhorn-repro` StorageClass, all
labelled `purpose=incident-2026-12-16`) is done: `kubectl get storageclass,pvc,pod -A -l purpose=incident-2026-12-16`
returns nothing, and no `repro` volume is left in Longhorn.

## References

- [#229](https://github.com/omelette-gay/coven/issues/229): the alert review that found it, and the alert fixes
- [rustfs/rustfs#9672](https://github.com/rustfs/rustfs/issues/9672): the upstream report of this problem
- [rustfs/rustfs#9687](https://github.com/rustfs/rustfs/pull/9687): the chart fix, on `main` but not in a stable chart
  release
- [rustfs/rustfs#9552](https://github.com/rustfs/rustfs/pull/9552): a 1.0.7 scanner change we suspected, ruled out
- [rustfs/rustfs#9462](https://github.com/rustfs/rustfs/issues/9462): another user with a very large usage cache, with
  a different symptom
- [#173](https://github.com/omelette-gay/coven/pull/173): RustFS logs to stdout
- [#231](https://github.com/omelette-gay/coven/pull/231): pinned Prometheus, Alertmanager, Loki and RustFS to strix
- [2026-12-14 incident](./2026-12-14-helm-exporter-target-down-after-moving-to-grimhilde.md): the same strix reboot on
  2026-12-11

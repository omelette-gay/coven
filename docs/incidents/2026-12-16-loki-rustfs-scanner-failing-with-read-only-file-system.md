# Loki's RustFS scanner failing on every cycle with "Read-only file system", with no alert

| | |
|---|---|
| **Status** | Ongoing (cause and fix are known and tested on a copy, but not yet applied to the live store) |
| **Detected** | 2026-12-16 (time not recorded), by Chris while reviewing alerts for [#229](https://github.com/omelette-gay/coven/issues/229). No alert fired |
| **Impact started** | Unknown. The earliest error in Loki is 2026-11-30 00:42 UTC, but RustFS only logged to stdout from 2026-11-27, so it could be earlier |
| **Resolved** | Not yet |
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
yet. Giving the pod an `emptyDir` at `/tmp` fixes it on a copy of the volume.

## Impact

- **The scanner can't persist usage data for `loki-chunks`.** `rustfs_scanner_bucket_failure_debt` has been 1 for that
  bucket. We haven't established whether this affects anything beyond usage statistics (such as lifecycle, healing or
  capacity reporting). Chunk reads and writes aren't affected.
- **Loki is writing chunks normally now.** In the hour before 2026-12-16 11:40 UTC it flushed 1,283 chunks, and every
  S3 `PutObject` to RustFS returned 200.
- **Chunk writes failed for about six hours on 2026-12-11**, after strix was rebooted: 170 `PutObject` 500s and 179
  chunk flush failures between about 12:00 and 18:40 UTC, then they stopped by themselves. We haven't checked whether
  any chunks were lost, or whether the failures were related to the scanner error (the scanner failure doesn't explain
  failed writes).
- **About 1.2 million log lines were discarded on 2026-12-09** at about 23:40 UTC (`rate_limited`, `too_far_behind`
  and `greater_than_max_sample_age`). This was the day [#231](https://github.com/omelette-gay/coven/pull/231) moved
  Loki to strix, so it is probably a backlog being replayed after a restart. That is not verified, and it may be
  unrelated.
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
| 2026-12-09 ~23:40 | About 1.2 million log lines discarded by Loki |
| 2026-12-11 12:05 | strix is rebooted by `rolling-reboot.yml`. Loki and `loki-rustfs` restart. Scanner failures continue on the new pod |
| 2026-12-11 12:12 | `loki-0`'s container exits with `Error` (exit 1) |
| 2026-12-11 ~12:00–18:40 | 170 S3 `PutObject` 500s and 179 flush failures, then they stop |
| 2026-12-16 | Found during the #229 alert review. About 9,300 failed scanner cycles in the previous day |
| 2026-12-16 12:55 | The volume is cloned. RustFS 1.0.7 on the clone fails the same way, so the fault is in the data and not the live pod |
| 2026-12-16 13:01 | RustFS 1.0.6 on a fresh clone loads the same data without error |
| 2026-12-16 13:17 | The 1.1.0-preview.1 binary (run from the GitHub release, as it has no image) fails the same way |
| 2026-12-16 13:28 | `strace` on the clone shows the failing call: `open("/tmp", O_TMPFILE)` returns `EROFS` |
| 2026-12-16 14:29 | RustFS 1.0.7 on a fresh clone with an `emptyDir` at `/tmp`: the cache loads and is rewritten, and the scanner stops failing |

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

Not yet applied. The fix, still to be done:

1. Add a `/tmp` `emptyDir` (the same as upstream's, with no size limit) to every RustFS store in `tfmodules/object-store/main.tf`, through the
   chart's `extraVolumes` and `extraVolumeMounts`, with a comment saying why. Test it in the testlab first. It restarts
   each RustFS pod.
2. Check it's fixed on `loki-rustfs`: scanner cycles succeed, `rustfs_scanner_bucket_failure_debt` goes to 0 (once a
   full scan of `loki-chunks` completes, which may take days), and Loki still writes chunks.
3. Once a stable chart release includes [#9687](https://github.com/rustfs/rustfs/pull/9687), remove our volume
   ([#268](https://github.com/omelette-gay/coven/issues/268)). Nothing breaks if it's forgotten: the chart's helper
   skips its own `/tmp` volume when `extraVolumeMounts` already mounts one.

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
- **Got lucky:** Loki is flushing chunks normally, and nothing we know of has been lost, but we haven't ruled out loss
  during the 2026-12-11 failures.

## Follow-up actions

- [ ] Apply the fix above (a `/tmp` volume for every RustFS store).
- [ ] Remove the workaround once the chart includes #9687 ([#268](https://github.com/omelette-gay/coven/issues/268)).

Monitoring gaps. [#229](https://github.com/omelette-gay/coven/issues/229) covers the first, needs a change for the
second, and doesn't cover the rest:

- [ ] `RustfsScannerFailuresDetected` uses `rustfs_scanner_failures_total`, which doesn't exist. It should use
  `rustfs_scanner_failed_cycles_total` or `rustfs_scanner_bucket_failure_debt`. **Covered:** #229's PR 1 rewrites it
  to fire on any increase in failed cycles over 30 minutes. It will fire straight away until this is fixed.
- [ ] Nothing alerts on a Longhorn volume's filesystem going read-only. **Needs a change to #229:** its PR 1 adds an
  alert on `longhorn_volume_file_system_read_only`, but that metric doesn't exist on coven, so the alert would never
  fire. Find another signal, such as `node_filesystem_readonly` (which has no series for Longhorn mounts at the moment)
  or an application-level one like `rustfs_scanner_bucket_failure_debt`. This incident wasn't a read-only volume, so
  it's worth deciding whether the alert is still wanted.
- [ ] Nothing alerts on S3 `PutObject` errors or chunk flush failures from Loki
  (`loki_ingester_chunks_flush_failures_total`). **Not covered.** We haven't checked whether any existing
  Loki alert would have fired on 2026-12-11.
- [ ] Nothing alerts on Loki discarding samples (`loki_discarded_samples_total`). **Not covered.** Decide whether it's
  worth an alert, as a burst after a restart may be normal.
- [ ] The kubelet's log rotation hides when a noisy fault started. Consider whether the scanner's log level can be
  lowered. **Not covered**, and not an alert.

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

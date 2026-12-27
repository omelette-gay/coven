# Loki's RustFS scanner stopped completing on 1.1.0 because of two half-deleted chunks

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-20 22:59 UTC, when [#330](https://github.com/omelette-gay/coven/issues/330) was opened |
| **Impact started** | 2026-12-20 21:32 UTC, when RustFS 1.1.0 was deployed |
| **Resolved** | 2026-12-27 ~22:57 UTC, when a cycle completed |
| **Severity** | Minor |
| **Alerts** | `RustfsScannerNotCompleting` (silenced for `loki-rustfs` while we waited for an upstream fix) |

## Summary

After the upgrade to RustFS 1.1.0, the scanner in Loki's store never completed a cycle. Two old log chunks had been left
half-deleted, with data on disk but no `xl.meta`, and 1.1.0 won't complete a bucket's scan while it has even one object
like that. Removing the two folders fixed it. One was left by two deletes that collided while the volume was stalled. We
don't know what caused the other.

## Impact

- Loki's store had no completed scan for a week, so its usage figures, which nothing uses, were stale.
- Its CPU use went from about 0.4 to 0.5 cores on 2026-12-26, just after the second chunk was found.
- Loki's reads and writes weren't affected, and no logs were lost: both chunks had reached the end of their 84-day
  retention.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-10-24 14:55–15:05 | Loki's volume stalls, on RustFS 1.0.3. Disk operations hang for over 5 seconds and Loki gets 503s |
| 2026-10-24 15:05 | Two deletes of the first chunk overlap, and neither finishes |
| 2026-12-20 20:13 | On 1.0.7, a cycle completes, after the fixes in the [2026-12-16 incident](./2026-12-16-loki-rustfs-scanner-failing-with-read-only-file-system.md) |
| 2026-12-20 21:32 | RustFS 1.1.0 is deployed |
| 2026-12-20 21:44 | The scanner logs `object_metadata_missing` for the first chunk. No cycle completes from here on |
| 2026-12-20 22:59 | #330 is opened. It puts the cause down to Loki writing during the scan, and waits for upstream fixes |
| 2026-12-26 15:04:58 | Loki deletes the second chunk. RustFS removes its `xl.meta` but not its data |
| 2026-12-26 15:09 | The scanner logs `object_metadata_missing` for the second chunk. CPU use steps up within 10 minutes |
| 2026-12-27 22:44 | A search of the volume, prompted by the delete-recovery warnings, finds the first chunk's unfinished deletes |
| 2026-12-27 22:52 | Both folders are copied off the volume, then deleted |
| 2026-12-27 ~22:57 | The cycle already under way completes, and the failure debt goes to 0 |
| 2026-12-27 23:10 | RustFS is restarted, to see whether the remaining delete-recovery warnings go. They come back |
| 2026-12-27 23:17 | The first scan after the restart fails with `scanner directory changed during traversal` ([rustfs/rustfs#10641](https://github.com/rustfs/rustfs/issues/10641)), as it did after the 2026-12-20 reboot |
| 2026-12-27 ~23:25 | S3 deletes clear two more leftovers, from 2026-10-06, and the warnings stop |
| 2026-12-27 ~23:26 | The next scan completes |

## Root cause

**One broken object blocks the whole bucket.** In 1.1.0, an object with data but no `xl.meta` counts as a failed object,
and a bucket's scan is only complete if it has none (`record_missing_erasure_metadata` and `snapshot_complete` in
`crates/scanner/src/scanner_folder.rs`). `main` had the same check on 2026-12-27.

**The first chunk: two deletes collided.** While the volume was stalled:

1. The first delete was prepared at 15:05:05.
2. Deletes timed out, and RustFS marked the disk faulty. It then failed to roll back nine deletes, which its logs don't
   name.
3. A second delete of the same chunk, presumably a retry, was prepared at 15:05:49, and moved `xl.meta` into its own
   transaction.
4. Both wrote `delete-quorum-committed`, but neither wrote `delete-commit-finished`.

RustFS kept retrying them. 1.1.0 doesn't settle them, although [rustfs/rustfs#9560](https://github.com/rustfs/rustfs/issues/9560), which is similar, was closed
as fixed in it. We don't know why the volume stalled.

**The second chunk: unknown.** It was deleted on 1.1.0, with no error, slow operation or restart logged around then.
Every delete Loki sent in those 10 minutes returned 200. It's the only one we know of in about 356,000 deletes after the
upgrade.

**The delete-recovery warnings had two more sources.** RustFS had logged `delete_recovery_status` every minute or two
since at least 2026-12-19, for three keys. One was the first chunk. The other two were chunks deleted on 2026-10-06, which
had only an `xl.meta.bkp` left. RustFS can't tell whether a delete like that finished, so it keeps the file and retries
for good. With no data left, they didn't stop scans completing.

## How we found it

The scanner names each broken object, about once a day:

```logql
{namespace="monitoring"} |= "object_metadata_missing" |= "scanner_folder_state"
```

This finds unfinished deletes on the volume, and took 5 seconds:

```shell
kubectl exec -n monitoring deploy/loki-rustfs -c rustfs -- find /data '(' -name 'recovery-delete-data*' \
  -o -name 'reserve-delete-data*' -o -name delete-prepared -o -name delete-quorum-committed -o -name xl.meta.bkp ')'
```

Our first search left out `xl.meta.bkp`, so it missed the two from October. RustFS also keeps some of those for its own
files in `/data/.rustfs.sys`, which are fine.

The files' timestamps (`ls -laR --full-time`) gave the times to look for in Loki. The second chunk had no unfinished
delete, so only the scanner's warning led to it.

To check the theory, we put a copy of each folder in a new RustFS 1.1.0 container with one healthy object. Either one
stopped its scans completing, while a container without them completed every one.

## Resolution

We copied both folders off the volume, checked the copies' checksums, and deleted the folders with `rm -r` inside the
pod. The next cycle to finish was complete. The silence on `RustfsScannerNotCompleting` was then removed.

RustFS's [recovery guide](https://github.com/rustfs/rustfs/blob/1.1.0/docs/operations/delete-transaction-recovery.md) says
not to remove these folders by hand, which we only read afterwards. It says to send the S3 delete again, so we did that for
the two from October, and it cleared them. It wouldn't have worked for the first two: in a local container, the delete
returned 503 for the first and 204 for the second, and left both on disk.

## Lessons

- The scanner had named the first chunk 12 minutes after the upgrade. We had an upstream bug that fitted the symptoms,
  so we didn't look at the other warnings in the store's log.
- Damage from October went unnoticed until a new version checked for it.
- Read the project's own docs before changing its files by hand.
- A long silence would have hidden the second chunk, which was a new fault.

## Follow-up actions

- [x] Find out why the `delete_recovery_status` warnings carried on after the folders were removed: two more leftovers,
      now cleared
- [x] Decide whether to report this upstream. Not for now: we can show what the leftovers do, but not how they happen
- [x] Say what to do if it happens again, as we don't know what caused the second chunk: it's in
      [diagnosing issues](../diagnosing-issues.md#rustfs-and-loki-storage-alerts)

## References

- [#330](https://github.com/omelette-gay/coven/issues/330), with the chunks' paths and the full evidence
- [Diagnosing issues: RustFS and Loki storage alerts](../diagnosing-issues.md#rustfs-and-loki-storage-alerts)

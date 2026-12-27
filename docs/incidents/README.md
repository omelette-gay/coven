# Incident log

One file per incident, so we can see what went wrong before, how we found it, and what we changed because of it. When
an alert looks familiar, search here first.

## When to write one

Write one for anything that affected the cluster or the services on it and needed a person to diagnose or fix it: an
outage, a degraded service, data loss or a near miss, or a burst of alerts with a shared cause. Don't write one for an
alert that resolved itself with no action, or one with an obvious cause and fix (e.g. `NodeNeedsRestarting`).

Write it while the details are fresh, ideally as part of the pull request that fixes it, and add it to the
[index](#index) below.

## File names

`YYYY-MM-DD-short-description.md`, for example `2026-10-23-litestream-stalled-k3s-datastore-writes.md`.

- The date is when the incident was first noticed, in UTC: when the first alert fired, or when someone first reported
  a problem, whichever came first. It isn't when the root cause started, as that's often only found later (and can
  change as you investigate). Record that in the timeline instead.
- The description says what happened, in lowercase words separated by hyphens. Describe the cause where it's known,
  rather than just the alert that fired.

## Format

Files are GitHub-flavoured Markdown. Use the template below. Times are UTC. If something isn't known, say so (and how
someone could find out) rather than leaving it out or guessing. Keep it blameless: describe what happened and why the
system allowed it, not who did it.

```markdown
# <Title>

| | |
|---|---|
| **Status** | Ongoing / Mitigated / Resolved |
| **Detected** | YYYY-MM-DD HH:MM UTC, and how (first alert, or who reported it) |
| **Impact started** | YYYY-MM-DD HH:MM UTC, if known |
| **Resolved** | YYYY-MM-DD HH:MM UTC |
| **Severity** | Minor / Major / Critical |
| **Alerts** | `AlertName`, ... |

## Summary

Two or three sentences: what broke, why, and how it was fixed.

## Impact

What users and services saw, and for how long.

## Timeline

| Time (UTC) | Event |
|---|---|
| YYYY-MM-DD HH:MM | ... |

## Root cause

## How we found it

The evidence, and the commands or queries that showed it, so the same checks can be used next time.

## Resolution

What fixed it, and links to the pull requests.

## Lessons

What went well, what didn't, and where we got lucky.

## Follow-up actions

- [ ] ...

## References

Links to pull requests, ADRs and docs.
```

### Follow-up actions

An unticked follow-up is a task that someone can do, and that has a clear end. Tick it when it's done, when we've decided
not to do it (say why), or when it's tracked somewhere else (link to it).

"If this happens again, do X" isn't a follow-up, as it could never be ticked. Put it in
[diagnosing issues](../diagnosing-issues.md), where someone will be looking when it does happen, and make sure an alert or
a symptom leads there. If we don't know the cause, say so in the root cause section.

## Index

| Date | Incident | Status |
|---|---|---|
| 2026-10-23 | [Litestream stalled k3s datastore writes, crash-looping leader-elected controllers](./2026-10-23-litestream-stalled-k3s-datastore-writes.md) | Resolved |
| 2026-11-14 | [The `minio/mc` image became unpullable, which failed the platform apply and left GlitchTip half-migrated](./2026-11-14-minio-mc-image-unavailable-blocked-glitchtip-apply.md) | Resolved |
| 2026-11-22 | [The new Vikunja database couldn't archive WAL to GCS, so it was never backed up and its disk filled](./2026-11-22-new-vikunja-database-could-not-archive-wal-to-gcs.md) | Resolved |
| 2026-11-27 | [Keycloak's database replica failed to start on the minimal image, which lacks the locale its config names](./2026-11-27-keycloak-replica-failed-to-start-on-minimal-image-missing-locale.md) | Resolved |
| 2026-11-27 | [Vikunja exhausted its database's connections during a bulk update and restarted](./2026-11-27-vikunja-exhausted-postgres-connections-during-bulk-update.md) | Resolved |
| 2026-12-07 | [A rolling reboot left every CNPG database's primary and replica on grimhilde](./2026-12-07-rolling-reboot-left-all-cnpg-instances-on-one-node.md) | Resolved |
| 2026-12-08 | [`HelmDeployFailed` missed k3s's `gateway-api-crd` chart failing to upgrade every 6 seconds for three days](./2026-12-08-helm-deploy-failed-alert-missed-gateway-api-crd-upgrade-loop.md) | Resolved |
| 2026-12-14 | [helm-exporter `TargetDown` after being scheduled on grimhilde](./2026-12-14-helm-exporter-target-down-after-moving-to-grimhilde.md) | Resolved |
| 2026-12-16 | [Loki's RustFS scanner failing on every cycle with "Read-only file system", with no alert](./2026-12-16-loki-rustfs-scanner-failing-with-read-only-file-system.md) | Resolved |
| 2026-12-17 | [grimhilde's OS updates were blocked for eight weeks because the EPEL signing key was never imported](./2026-12-17-grimhilde-os-updates-blocked-by-unimported-epel-key.md) | Resolved |
| 2026-12-20 | [Grist document API calls were routed to an unreachable pod IP after the cluster reboot, with no alert](./2026-12-20-grist-doc-api-calls-routed-to-unreachable-pod-ip-after-cluster-reboot.md) | Resolved |
| 2026-12-20 | [Loki's RustFS scanner stopped completing on 1.1.0 because of two half-deleted chunks](./2026-12-20-loki-rustfs-scans-blocked-by-two-half-deleted-chunks.md) | Resolved |
| 2026-12-27 | [A rolling reboot took down the databases by rebooting grimhilde while it had every primary](./2026-12-27-rolling-reboot-took-down-databases-by-rebooting-grimhilde-too-soon.md) | Resolved |

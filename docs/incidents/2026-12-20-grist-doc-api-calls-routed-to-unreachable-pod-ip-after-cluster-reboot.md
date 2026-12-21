# Grist document API calls were routed to an unreachable pod IP after the cluster reboot

| | |
|---|---|
| **Status** | Mitigated |
| **Detected** | 2026-12-20 23:54 UTC, when Claude's Grist MCP server failed to write to the Health and Fitness doc (reported by Chris) |
| **Impact started** | Unknown: between 2026-12-20 19:11 UTC (the last successful doc write through the MCP server) and 23:54 UTC. Probably at the cluster reboot earlier on 20 Dec |
| **Resolved** | Mitigated 2026-12-21 00:00 UTC by opening the doc in the browser. Root cause not yet confirmed |
| **Severity** | Minor |
| **Alerts** | None |

## Summary

After the cluster was rebooted on 20 Dec, every Grist API call that opened a document failed with
`connect EHOSTUNREACH 10.42.0.203:8484`, while org-level calls and the Grist web UI kept working. Opening the affected
doc in the browser made API calls work again. The likely cause is a document or doc-worker assignment in Valkey that
survived the reboot and still pointed at an old pod IP, but this hasn't been confirmed.

## Impact

- Document reads and writes through the Grist MCP server failed for the Health and Fitness doc
  (`tJxDHpcgvwWE53Wny7Pevs`), so Claude couldn't log data until the doc was opened in the browser.
- The Grist web UI worked throughout.
- It's not known whether other docs were affected, or whether anything other than the MCP server saw errors.
- No alert fired, and no data was lost.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-12-20 19:11 | Last known successful doc write through the Grist MCP server. |
| 2026-12-20, time unknown | Cluster rebooted. Exact time: check node boot times (`kubectl get nodes -o wide`, `uptime` on each node) or the reboot logs. |
| 2026-12-20 23:54 | MCP `add_records` and `query_document` calls on the Health and Fitness doc fail with `connect EHOSTUNREACH 10.42.0.203:8484`. |
| 2026-12-20 23:55 | Outline responds normally, so the cluster and ingress are up. Chris confirms she can use Grist in the browser. |
| 2026-12-20 23:56 | MCP `list_orgs` succeeds, but `add_records` on the doc still fails with the same address. |
| 2026-12-21 00:00 | Chris opens the doc in the browser on her phone. The next MCP `add_records` call succeeds, and so does the one after it. |

## Root cause

Not yet confirmed. The working hypothesis:

- `10.42.0.0/16` is k3s's default pod CIDR, and 8484 is Grist's default port, so document requests were being sent to
  a specific pod IP rather than a Service.
- Only document-level calls failed, and org-level calls worked. That points at Grist's document routing: the home
  server forwards a document's requests to the doc worker it's assigned to, using the worker's registered internal
  address. These assignments and registrations live in Valkey.
- The reboot gave every pod a new IP. If Valkey persists its data, the old assignment for this doc, or the old worker
  registration, came back pointing at `10.42.0.203`, and nothing expired it.
- Opening the doc in the browser seems to have triggered a reassignment to a live worker.

To confirm:

- Whether any pod currently has `10.42.0.203`: `kubectl get pods -A -o wide | grep 10.42.0.203`.
- What Valkey holds for doc workers and doc assignments, and whether any entries still point at old pod IPs.
- Whether Valkey persists to disk (RDB or AOF) and whether Grist needs that.
- What address the doc workers advertise (`APP_DOC_INTERNAL_URL`, or the equivalent in this deployment), and whether
  it could be something stable instead of the pod IP.
- How Grist is meant to detect and drop dead workers, and why it didn't here.
- Whether the MCP server caches anything about doc workers. The fix lining up with opening the doc in the browser
  makes this less likely.

## How we found it

- The error message from the MCP server named the address: `connect EHOSTUNREACH 10.42.0.203:8484`.
- Comparing calls: `list_orgs` worked, document calls (`add_records`, `query_document`) failed, and other services on
  the cluster (Outline) were fine. That narrowed it to Grist's document routing.

## Resolution

Mitigated by opening the doc in the Grist web UI, which appears to have reassigned it to a live doc worker. The
underlying cause is still to be investigated and fixed.

## Lessons

- Nothing alerted. The failure only showed up because Claude tried to write to the doc. Grist's health checks
  presumably passed, because the web UI and org-level API kept working.
- A cluster-wide reboot changes every pod IP, so any state keyed on pod IPs that survives a restart is a risk.
- We got lucky that the trigger was obvious from the error message and that a browser load fixed it.

## Follow-up actions

- [ ] Confirm the root cause (see the checks under Root cause).
- [ ] Fix it so doc routing survives pod IP changes, e.g. stable worker addresses, no persistence for Grist's routing
      state, or cleaning up stale entries on startup.
- [ ] Add a synthetic check or alert that does a document-level API read for at least one doc, not just a health or
      org-level check.
- [ ] Add a post-reboot check for Grist document access to the reboot runbook, if there is one.
- [ ] Check whether other docs were affected.

## References

- [Grist self-hosting docs](https://support.getgrist.com/self-managed/)

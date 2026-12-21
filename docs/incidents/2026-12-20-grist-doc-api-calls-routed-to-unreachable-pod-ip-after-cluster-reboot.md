# Grist document API calls were routed to an unreachable pod IP after the cluster reboot

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-20 23:54 UTC, when Claude's Grist MCP server failed to write to the Health and Fitness doc (reported by Chris) |
| **Impact started** | Unknown: between 2026-12-20 19:11 UTC (the last successful doc write through the MCP server) and 23:54 UTC. Probably at the cluster reboot earlier on 20 Dec |
| **Resolved** | 2026-12-21 11:44 UTC. Mitigated at 00:00 by opening the doc in the browser; fixed by the worker ID change, checked after it deployed |
| **Severity** | Minor |
| **Alerts** | None |

## Summary

After the cluster was rebooted on 20 Dec, every Grist API call that opened a document failed with
`connect EHOSTUNREACH 10.42.0.203:8484`, while org-level calls and the Grist web UI kept working. Opening the affected
doc in the browser made API calls work again. The cause was a document's worker assignment in Valkey, which survived the
reboot and still named the old pod's IP. Grist only drops a dead worker when a document is opened in a browser, not on
API calls. The worker now has a fixed ID and address, so the assignment can't go stale.

## Impact

- Document reads and writes through the Grist MCP server failed for the Health and Fitness doc
  (`tJxDHpcgvwWE53Wny7Pevs`), so Claude couldn't log data until the doc was opened in the browser.
- The Grist web UI worked throughout.
- No other docs were affected, as Valkey held one assignment. Only API and MCP calls failed; browser use was fine.
- No alert fired, and no data was lost.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-12-20 19:11 | Last known successful doc write through the Grist MCP server. |
| 2026-12-20 22:29 | strix goes NotReady as the reboot starts (22:30:18: the kubelet is refusing pods with `NodeShutdown`). It's back at about 22:32, and the new Grist pod registers as `10.42.0.75_8484` at 22:36. |
| 2026-12-20 23:54 | MCP `add_records` and `query_document` calls on the Health and Fitness doc fail with `connect EHOSTUNREACH 10.42.0.203:8484`. |
| 2026-12-20 23:55 | Outline responds normally, so the cluster and ingress are up. Chris confirms she can use Grist in the browser. |
| 2026-12-20 23:56 | MCP `list_orgs` succeeds, but `add_records` on the doc still fails with the same address. |
| 2026-12-21 00:00 | Chris opens the doc in the browser on her phone. The next MCP `add_records` call succeeds, and so does the one after it. |
| 2026-12-21 11:39 | The fix deploys: the new Grist pod registers as worker `grist` at the Service's address. |
| 2026-12-21 11:44 | The Grist pod is force-deleted, and the next MCP read on the doc works. |

## Root cause

Grist keeps each document's worker assignment in Valkey, Valkey persists its data, and the worker's ID and address
are the pod's IP. After the reboot the old pod's IP no longer existed, but the assignment survived.

- Grist's worker ID and internal URL default to the pod's IP and port. The pod logs `docWorkerId: 10.42.0.75_8484`
  and `docWorkerAddressSource: redis`. Nothing in `tfmodules/grist` overrode them.
- Valkey keeps an append-only file on a Longhorn volume, deliberately, so login sessions and MCP refresh tokens
  survive restarts. So the `doc-<id>` assignment did too.
- At 23:54 the pod logged `assignDocWorker tJxDHpcgvwWE53Wny7Pevs already assigned to 10.42.0.203_8484` on every API
  call. No pod had that IP.
- Only the browser path drops a dead worker. At 23:59:04 the log has `fetch from
  http://10.42.0.203:8484/tJxDHpcgvwWE53Wny7Pevs/app.html failed convincingly, removing that worker`, then
  `removeWorker`, then `assigned to 10.42.0.75_8484`. In Grist 1.7.23, `getWorker` (`DocWorkerUtils.ts`, used for
  `app.html`) evicts a worker whose connection fails. `DocApiProxy.ts`, which serves API and MCP calls, looks up the
  assignment and forwards to it, and on failure only logs and closes the connection. This is a known upstream gap:
  [grist-core#1639](https://github.com/gristlabs/grist-core/issues/1639).
- The old pod never deregistered. Grist removes its own registration on a graceful shutdown, and the old pod's logs
  show no `removeWorker`. The kubelet's graceful node shutdown was active (the journal has `Pod admission denied ...
  reason="NodeShutdown"` at 22:30:18), so the pod was probably stopped, but not in a way that let it deregister. The
  likeliest reason is stop order: the kubelet stops all priority-0 pods in parallel, including Valkey, which exits
  almost at once, and deregistering is a write to Valkey. This is unconfirmed, as the pod's logs end at 22:17 (its
  log shipper is stopped in the same batch).

Other documents weren't affected: Valkey held one assignment, for this document, and the other worker registrations
had already been removed. The cluster rebooted at about 22:30 UTC (strix's node went NotReady at 22:29:45 and came
back at about 22:32).

## How we found it

- The error message from the MCP server named the address: `connect EHOSTUNREACH 10.42.0.203:8484`.
- Comparing calls: `list_orgs` worked, document calls (`add_records`, `query_document`) failed, and other services on
  the cluster (Outline) were fine. That narrowed it to Grist's document routing.
- Grist's own logs (`DocWorkerMap.assignDocWorker ... already assigned to 10.42.0.203_8484`), then Valkey's keys
  (`worker-*`, `doc-*`) and Grist's source for how assignments are checked and dropped.

## Resolution

Mitigated by opening the doc in the Grist web UI, which reassigned it to the live worker.

The fix, in `tfmodules/grist`: the worker has a fixed ID (`GRIST_DOC_WORKER_ID=grist`) and its address is the Service
(`APP_DOC_INTERNAL_URL=http://grist.grist.svc.cluster.local:8484`), so an assignment is valid whichever pod is
running and whatever its IP. With one worker at a time, this needs the Deployment to use `Recreate` rather than
rolling updates, so deploys now take Grist down for about 30 seconds.

## Lessons

- Nothing alerted. The failure only showed up because Claude tried to write to the doc. Grist's health checks
  presumably passed, because the web UI and org-level API kept working.
- A cluster-wide reboot changes every pod IP, so any state keyed on pod IPs that survives a restart is a risk. Valkey's
  persistence is deliberate, so the fix was to stop keying on the IP.
- We got lucky that the trigger was obvious from the error message and that a browser load fixed it.

## Follow-up actions

- [x] Confirm the root cause.
- [x] Check whether other docs were affected: no, Valkey held one assignment.
- [x] Make doc routing survive pod IP changes: fixed worker ID and address, with `Recreate` updates (this PR).
- [x] Check the fix after it deployed: on 2026-12-21 the Grist pod was force-deleted (`kubectl delete pod --force
      --grace-period=0`), and an MCP read on the document worked afterwards without opening it in a browser. The new
      pod registered as the same worker (`grist`) with a new IP. The log showed a fresh assignment rather than an
      existing one, so this doesn't prove a stale assignment is replaced; the next reboot will.

## References

- [Grist self-hosting docs](https://support.getgrist.com/self-managed/)
- [grist-core#1639: Grist doesn't detect unavailable workers or reassign documents automatically](https://github.com/gristlabs/grist-core/issues/1639)

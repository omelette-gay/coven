# A rolling reboot took down the databases by rebooting grimhilde while it had every primary

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-27 ~22:30 UTC, when Chris noticed many apps still down after strix was back |
| **Impact started** | 2026-12-27 22:24 UTC, when grimhilde shut down (strix's own reboot, from 22:21, is an expected outage) |
| **Resolved** | 2026-12-27 ~22:33 UTC, without intervention |
| **Severity** | Minor |
| **Alerts** | `HttpProbeFailed`, `AlertmanagerFailedToSendAlerts`, `AlertmanagerClusterFailedToSendAlerts` |

## Summary

`rolling-reboot.yml` rebooted strix, which moved every CNPG primary to grimhilde, then started on grimhilde 11 seconds
after uncordoning strix. The CNPG operator wasn't running yet and the standbys on strix weren't ready, so nothing could
take over, and the apps on strix had no database until grimhilde was back. The playbook now waits for the databases
before cordoning a node, and again before rebooting it.

## Impact

- Keycloak, Outline, Grist, Vikunja, Grafana and wedding were down for about 5 to 8 minutes longer than strix's reboot
  needed. Their probes failed until between 22:30 and 22:32.
- GlitchTip's web pod stayed up and its probe passed, but it had no database until 22:31.
- Home Assistant was down while grimhilde rebooted, as expected.
- We found no sign of data loss: all eight clusters came back healthy with both instances.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-12-27 22:21:16 | strix is cordoned. CNPG starts switching the seven primaries on it to grimhilde |
| 2026-12-27 22:21:18 | strix starts shutting down, with the switchovers still under way. They finish by 22:21:29 |
| 2026-12-27 22:23:50 | strix is Ready |
| 2026-12-27 22:24:01 | strix is uncordoned |
| 2026-12-27 22:24:12 | grimhilde is cordoned, and starts shutting down a second later |
| 2026-12-27 22:24:33 | The CNPG operator, restarted with strix, gets its leader lease |
| 2026-12-27 22:24:40 | CNPG fails Home Assistant's database over to strix |
| 2026-12-27 22:28:40 | grimhilde is Ready. It's uncordoned 10 seconds later |
| 2026-12-27 22:29:35 | The primaries on grimhilde start coming back |
| 2026-12-27 22:30:03 | `switch-to-preferred-zone` moves the primaries of the five clusters that are healthy |
| 2026-12-27 22:31:07 | GlitchTip's primary, the last, is ready |
| 2026-12-27 22:32:39 | Every database is healthy and every pod is ready |
| 2026-12-27 ~22:35 | The job moves the other three primaries back to strix |

## Root cause

The playbook relied on cordoning a node to move its primaries to the other one, but didn't check that it had. That
needs a running CNPG operator and a ready standby on the other node. Straight after strix's reboot there was neither:

- The operator runs on strix. It became leader 21 seconds after grimhilde was cordoned, when grimhilde was already
  shutting down.
- The standbys' PostgreSQL containers on strix started between 22:24:32 and 22:25:07, but didn't become ready until
  about 22:30, once their primaries were back. We think that's because a standby has to connect to its primary first,
  but didn't confirm it.

The only check between nodes was that the node was Ready. When [#327](https://github.com/omelette-gay/coven/pull/327)
removed the drain, it left out waits for CNPG on purpose, as switchovers and switch-backs heal themselves. They do, but
not before the next node reboots. The same playbook worked on 2026-12-20, so it depended on timing.

The first cordon was a race too: strix started shutting down 2 seconds after it was cordoned, before the switchovers
had finished.

## How we found it

```shell
kubectl get events -A --sort-by=.lastTimestamp  # Node and Cluster events: cordons, shutdowns and SwitchingOver
kubectl logs -n cnpg-system deploy/cnpg-cloudnative-pg --timestamps  # "Successfully acquired lease" at 22:24:33
kubectl logs -n cnpg-system job/<latest switch-to-preferred-zone job>
kubectl get clusters.postgresql.cnpg.io -A
```

There were `SwitchingOver` events for strix's cordon, but none for grimhilde's.

`AlertmanagerFailedToSendAlerts` was a side effect: Alertmanager couldn't reach this-is-fine on grimhilde while it
rebooted. The last failure was at 22:29:53, but the alert looks back 15 minutes, so it carried on firing after
`NodeCordoned` stopped holding it back.

## Resolution

The databases recovered by themselves once grimhilde was back. To stop it happening again, `rolling-reboot.yml` now
waits:

- before cordoning a node, for every database to be healthy, with all its instances ready and its primary in its
  preferred zone
- before rebooting it, for the primaries to have left the node

If either wait times out, the playbook fails and lists the databases it was waiting for.

## Lessons

- "It heals itself" isn't enough between two steps that each take away one half of a redundant pair.
- A node being Ready says nothing about whether what runs on it is.
- The databases and the switch-back job did recover with no help.

## Follow-up actions

- [ ] Check both waits on the next rolling reboot of coven. The testlab has one node, so it can't exercise them

## References

- [#327](https://github.com/omelette-gay/coven/pull/327), which removed the drain and the waits
- [#301](https://github.com/omelette-gay/coven/issues/301), setting `failoverDelay`, which is 0 today, so CNPG failed
  Home Assistant's database over straight away
- [ADR 013](../adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)
- [The 2026-12-07 incident](./2026-12-07-rolling-reboot-left-all-cnpg-instances-on-one-node.md), the last time a rolling
  reboot didn't wait for the databases

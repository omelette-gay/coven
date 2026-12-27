# A rolling reboot left every CNPG database's primary and replica on grimhilde

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-07 ~21:56 UTC, when Chris noticed after the rolling reboot finished |
| **Impact started** | 2026-12-07 21:46 UTC, when strix was drained |
| **Resolved** | 2026-12-07 ~22:10 UTC, when the replicas were moved back to strix |
| **Severity** | Minor (a near miss: no outage, but no database could fail over if grimhilde went down) |
| **Alerts** | `CNPGClusterInstancesOnSameNode`, `CNPGClusterHAWarning`, `CNPGClusterHACritical` |

## Summary

A rolling reboot of strix moved every CNPG replica onto grimhilde, where all the primaries already were. The
playbook's last step should have moved them back, but it ran before the replicas were up and skipped them without
reporting it. And even if it had worked, nothing steered the recreated pods to strix: CNPG's anti-affinity uses
`topology.kubernetes.io/zone`, which neither node had. The fix labels the nodes with their zone and rewrites the
rebalance step.

## Impact

- From 21:46 UTC, all seven CNPG clusters (GlitchTip, Grist, Home Assistant, Keycloak, Outline, Vikunja, wedding) had
  both instances on grimhilde. Had grimhilde gone down, every database would have gone down with it, with no replica
  elsewhere to fail over to.
- Grist's replica was moved to strix at 21:53 UTC, almost certainly by the playbook's old rebalance step (see
  [Root cause](#root-cause)). The other six stayed on grimhilde.
- No database had an outage and no data was lost: the primaries were already on grimhilde and kept running.
- Apps evicted from strix restarted on grimhilde as usual for a drain. Vikunja and GlitchTip failed their liveness
  probes a few times while strix's API server was down. Public sites were down while strix was drained, as expected,
  because Traefik only runs there.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-12-07 09:52–10:37 | The PostgreSQL image update rolls each database's pods. Afterwards, every primary is on grimhilde and every replica on strix (how the primaries all ended up there wasn't checked) |
| 2026-12-07 21:45 | The rolling reboot drains strix. Its switchover step has nothing to do, since no primary is on strix |
| 2026-12-07 21:46 | Every replica on strix is evicted and recreated on grimhilde, the only schedulable node |
| 2026-12-07 21:46–21:53 | strix's API server, the only one, is down. The new replicas can't reach it and crash-loop |
| 2026-12-07 21:51 | strix is back up after rebooting |
| ~21:53 | strix is uncordoned and the rebalance step runs. Grist's replica is deleted and recreated on strix; the rest are left alone |
| 2026-12-07 21:54 | `CNPGClusterInstancesOnSameNode` fires for the other six clusters |
| 2026-12-07 ~21:56 | Chris notices all the CNPG pods on grimhilde and starts investigating |
| 2026-12-07 ~21:58 | All seven clusters are healthy, six of them on grimhilde only |
| 2026-12-07 ~22:10 | Zone labels added to the nodes by hand, and the new rebalance script moves the six replicas to strix. `CNPGClusterInstancesOnSameNode` clears |

## Root cause

There were two causes, and either alone would have left the replicas on grimhilde.

**The anti-affinity was a no-op.** The CNPG cluster chart's default is `preferred` pod anti-affinity on
`topology.kubernetes.io/zone`. Nothing set that label on either node: we label them with our own
`coven.omelette.gay/location`, which CNPG doesn't know about. Without the label, the scheduler treated both nodes as
equally good for a replica, so nothing kept a replica away from its primary. This has probably been the case since the
first database.

**The rebalance step ran too early and hid its failures.** The last task in `plays/rolling-reboot.yml` ran straight
after uncordoning strix. It found each cluster's replica by its `cnpg.io/instanceRole=replica` label. Replicas only get
that label once they're running. These had been crash-looping while the API server was down, so most were still
unlabelled. For those clusters, the `jsonpath` lookup found nothing and the task skipped them. The task had
`failed_when: false` and `changed_when: false`, so the playbook reported success either way. Grist's replica seems to
have been labelled by then, so it was deleted and, by chance, recreated on strix. The operator's log shows it
recreating the pod after something else had deleted it, and the old step is the only candidate, though we can't prove
that without an audit log.

The playbook's own switchover step depends on rebalancing working. If both instances of a cluster are on the node about
to be drained, there's no replica on another node to promote, and the step fails.

## How we found it

```shell
kubectl get clusters.postgresql.cnpg.io -A -o wide
kubectl get pods -A -l cnpg.io/podRole=instance -o wide -L cnpg.io/instanceRole  # all on grimhilde, replicas unlabelled
kubectl get pod -n glitchtip db-cluster-1 -o jsonpath='{.spec.affinity}'         # topologyKey: topology.kubernetes.io/zone
kubectl get nodes -L topology.kubernetes.io/zone                                 # empty on both nodes
kubectl logs -n keycloak db-cluster-2 -c postgres --previous                     # "waiting for the API server to be reachable"
```

The timeline came from Kubernetes events in Loki:

```logql
{job="loki.source.kubernetes_events"} != "longhorn-node-controller" |~ "kind=Node|reason=Killing"
{namespace="cnpg-system"} |= "grist" != "Cannot extract Pod status"   # "Creating new Pod to reattach a PVC" at 21:53:50
```

## Resolution

[Pull request #207](https://github.com/omelette-gay/coven/pull/207) does three things:

- adds `topology.kubernetes.io/zone=gs` and `=xdc` to the nodes' `node-label` in the inventory, so CNPG's anti-affinity
  works
- rewrites the rebalance step. It now waits for each cluster to be healthy, finds replicas as the instance pods that
  aren't the current primary, moves them one at a time, and fails if one can't be moved
- fixes the Kubernetes events labels in [diagnosing issues](../diagnosing-issues.md), which were wrong

Before it was merged, we added the zone labels by hand with `kubectl label node`, with the values the inventory sets,
and ran the new rebalance step's script on its own. It moved the six co-located replicas to strix one at a time, and
`CNPGClusterInstancesOnSameNode` cleared.

## Lessons

- Steps that swallow their own errors hide failures. A step that's meant to restore redundancy should fail loudly.
- The chart's anti-affinity looked like it was working, but nothing checked that the label it relies on existed.
- `CNPGClusterInstancesOnSameNode` fired and was the right alert. (`CNPGClusterHAWarning` also fired, but it fires all
  the time for two-instance clusters, as it wants at least two streaming replicas, so it's silenced.)
- We got lucky that grimhilde stayed up.

## Follow-up actions

- [x] In the testlab, check that k3s applies a `node-label` added after the node registered. coven's nodes were
      labelled by hand, so the host configuration run can't show it there. It does, once k3s restarts (checked
      2026-12-27 on v1.37.4)
- [x] Move the six co-located replicas back to strix, and check `CNPGClusterInstancesOnSameNode` clears

## References

- [Pull request #207](https://github.com/omelette-gay/coven/pull/207)
- [plays/rolling-reboot.yml](../../plays/rolling-reboot.yml)
- [Cluster overview: nodes](../cluster-overview.md#nodes)

# helm-exporter `TargetDown` after being scheduled on grimhilde

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-14 ~11:00 UTC, `TargetDown` alert for `helm-exporter` |
| **Impact started** | 2026-12-11 12:08 UTC (strix rebooted, pod rescheduled to grimhilde) |
| **Resolved** | 2026-12-14, by [#253](https://github.com/omelette-gay/coven/pull/253) |
| **Severity** | Minor (helm-exporter's metrics are unavailable, so the `HelmDeploy*` alerts have no data, but no service is affected) |
| **Alerts** | `TargetDown` for `job="helm-exporter"` |

## Summary

helm-exporter's Prometheus scrape target has been intermittently or fully down since it was rescheduled to grimhilde
on 2026-12-11. On grimhilde, every Kubernetes API call crosses the WireGuard tunnel to strix (the only controller),
which roughly doubles the scrape time. With 581 accumulated Helm release secrets in the cluster (no `max_history` on
any `helm_release`), the metrics endpoint takes 8–10 seconds to respond from grimhilde, right at the default 10-second
Prometheus scrape timeout. The kube-prometheus-stack v96 upgrade on 2026-12-14 added another ~1 MB revision, pushing
scrape times from intermittently over the timeout to consistently at or above it.

## Impact

- helm-exporter's metrics are unavailable, so the `HelmDeployFailed`, `HelmDeployStuck`, `HelmDeployUnknown` and
  `HelmReleaseUpgradeLoop` alerts have no data and can't fire. The `gateway-api-crd` upgrade loop
  ([#213](https://github.com/omelette-gay/coven/issues/213)) is still ongoing, and the alert for it is now blind.
- No service is affected. Helm releases themselves are fine.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-12-08 ~19:30–23:40 | A batch of pull requests merged, including #220 (resource requests). helm-exporter redeployed as revision 5 |
| 2026-12-09 18:42 | #231 merged: Prometheus, Alertmanager, Loki and their RustFS pinned to strix with node affinity. helm-exporter was not included |
| 2026-12-10 20:46 | #241 merged: monitoring exporter resource requests resized. kube-prometheus-stack redeployed, but helm-exporter's chart didn't change |
| 2026-12-11 12:08 | Strix reboots (OS updates). All pods on strix are evicted. The pinned monitoring workloads reclaim strix; helm-exporter, with no affinity, is scheduled on grimhilde |
| 2026-12-11 ~12:15 | Scrape times jump from ~5 s (strix) to ~8 s (grimhilde). The default scrape timeout is 10 s |
| 2026-12-11 14:00 | `TargetDown` goes pending |
| 2026-12-11 14:30 | `TargetDown` fires briefly, then resolves as scrapes flap |
| 2026-12-11–13 | Intermittent scrape failures. `TargetDown` goes pending a few more times but doesn't sustain |
| 2026-12-13 21:44 | #247 merged: kube-prometheus-stack upgraded to v95. Another ~1 MB release revision added |
| 2026-12-14 10:07 | #250 merged: kube-prometheus-stack upgraded to v96. Another ~1 MB revision. Scrape time rises from ~8.5 s to 10.0 s |
| 2026-12-14 11:00 | `TargetDown` fires and stays firing. Scrapes now consistently hit the 10 s timeout |

## Root cause

Three things combined:

1. **helm-exporter was not pinned to strix with the rest of the monitoring stack.** When Prometheus, Alertmanager
   and Loki were given node affinity for strix in #231, helm-exporter was overlooked. After a strix reboot on Dec 11,
   the scheduler placed it on grimhilde.

2. **On grimhilde, every Kubernetes API call crosses the WireGuard tunnel to strix.** helm-exporter uses a Kubernetes
   informer to watch all Helm release secrets. With 581 secrets in the cluster (the largest being kube-prometheus-stack
   at ~1 MB per revision, 25 revisions), the metrics endpoint takes 8–10 s to respond from grimhilde, compared to
   3.5–5 s from strix. When the informer's watch drops over the tunnel (observed in the logs as `http2: client
   connection lost`), it re-lists all secrets, which causes occasional longer spikes.

3. **The default Prometheus scrape timeout is 10 seconds.** Neither the Prometheus CR nor helm-exporter's
   ServiceMonitor sets a `scrapeTimeout`, so it defaults to 10 s. The 8–10 s scrape time from grimhilde is right at
   that boundary. After the v95 and v96 upgrades added two more ~1 MB release revisions, the scrape time reached
   10.0 s and every scrape started timing out.

The number of Helm secrets (581) is a contributing factor. No `helm_release` in the repo sets `max_history`, so the
Terraform provider's default of 0 (unlimited) applies and revisions accumulate indefinitely. The Helm CLI defaults to
10. The largest accumulations are kube-prometheus-stack (25 revisions, ~1 MB each) and girlsclub (71 revisions, from
the upgrade loop in the [2026-12-08 incident](./2026-12-08-helm-deploy-failed-alert-missed-gateway-api-crd-upgrade-loop.md)).

## How we found it

The alert said `TargetDown` for `helm-exporter`. The pod was running and its Service had endpoints, so the scrape
itself was the problem:

```shell
# Target status shows the timeout
curl -s http://localhost:9090/api/v1/targets | jq '.data.activeTargets[] | select(.labels.job=="helm-exporter") | {health, lastError, lastScrapeDuration}'
# {"health":"down","lastError":"Get \"http://10.42.1.196:9571/metrics\": context deadline exceeded","lastScrapeDuration":10.000659806}
```

The scrape duration history showed which node each pod had been on, and the correlation with scrape time:

```shell
# On strix (10.42.0.x): 3.5–5.2 s, 0 flaps
# On grimhilde (10.42.1.x): 7.7–10.0 s, 217 flaps
curl -s http://localhost:9090/api/v1/query_range \
  --data-urlencode 'query=scrape_duration_seconds{job="helm-exporter"}' \
  --data-urlencode 'start=2026-12-01T00:00:00Z' --data-urlencode 'end=2026-12-14T23:59:59Z' --data-urlencode 'step=12h'
```

The strix reboot at 12:08 on Dec 11 was confirmed by `node_boot_time_seconds`. The 581 Helm secrets were counted
with `kubectl get secrets -A -l owner=helm --no-headers | wc -l`.

## Resolution

1. Pin helm-exporter to strix alongside the rest of the monitoring stack, so it doesn't cross the tunnel for API
   calls.
2. Set `max_history = 10` on every `helm_release` in the repo, matching the Helm CLI default, so revisions stop
   accumulating and the total data volume stays bounded.

## Lessons

- **Went well:** the scrape duration metric made it straightforward to correlate the problem with pod placement.
- **Didn't go well:** when the monitoring stack was pinned to strix, helm-exporter was missed. It's part of the same
  module but wasn't mentioned alongside Prometheus and Alertmanager.
- **Didn't go well:** the default 10 s scrape timeout was never explicitly reviewed. For an exporter that queries the
  Kubernetes API, 10 s is tight even on a good day.
- **Got lucky:** the Helm alerts losing their data source is a monitoring gap, but no Helm release actually failed
  during this window (other than `gateway-api-crd`, which was already known).

## Follow-up actions

None. We considered setting an explicit `scrapeTimeout` on helm-exporter's ServiceMonitor, but with it pinned to
strix the default is fine, and overriding it would be surprising without a clear reason.

## References

- [#253](https://github.com/omelette-gay/coven/pull/253): the fix (pins helm-exporter to strix and limits Helm history)
- [#231](https://github.com/omelette-gay/coven/pull/231): pinned Prometheus, Alertmanager, Loki and RustFS to strix
- [#250](https://github.com/omelette-gay/coven/pull/250): kube-prometheus-stack v96
- [2026-12-08 incident](./2026-12-08-helm-deploy-failed-alert-missed-gateway-api-crd-upgrade-loop.md): the
  `gateway-api-crd` upgrade loop, which contributed 71 `girlsclub` revisions to the secret count

# 012: Scrape k3s shared metrics once instead of five times

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-14 |
| **Related** | [k3s-io/k3s#3619](https://github.com/k3s-io/k3s/issues/3619), #213, [docs/cluster-overview.md](../cluster-overview.md) |

## Context

k3s runs the API server, scheduler, controller manager and kube-proxy in a single process. Each component exposes its
metrics on a different port, but because they share a process, every port serves the full set of metrics from all
components
([k3s-io/k3s#3619](https://github.com/k3s-io/k3s/issues/3619#issuecomment-1991598167)).

kube-prometheus-stack creates a separate ServiceMonitor for each component, so Prometheus scraped the same metrics five
times under five different `job` labels (`apiserver`, `kubelet`, `kube-scheduler`, `kube-controller-manager`,
`kube-proxy`). We already dropped some high-cardinality histograms from each scrape (`k3s_metric_drops` in
`main.tf`), but the duplication still accounted for about 200k of the 526k active series — roughly 37% of the TSDB.

The Prometheus persistent volume (20 GiB) was at 87% capacity, with the `KubePersistentVolumeFillingUp` alert flapping.
The helm-controller retry loop from #213 was also contributing by increasing the API server request rate (from 18 to
69 requests/second), which inflates the cardinality of request-level metrics like `apiserver_request_total`.

## Decision

Disable the `kubeScheduler`, `kubeControllerManager` and `kubeProxy` scrapes (`enabled: false`). Keep:

- **`kubeApiServer`** — the canonical source for the shared metrics.
- **`kubelet`** — has genuinely unique metrics from cAdvisor, `/metrics/probes` and `/metrics/resource`, plus the
  kubelet's own metrics.
- **`coreDns`** / **`kubeDns`** — CoreDNS runs as a separate pod with its own metrics.

Also:

- Drop five more high-cardinality histogram buckets that nothing in our alerts or dashboards references
  (`apiserver_watch_events_dispatch_duration_seconds_bucket`,
  `apiserver_watch_list_duration_seconds_bucket`,
  `apiserver_storage_list_duration_seconds_bucket`,
  `apiserver_watch_cache_read_wait_seconds_bucket`,
  `apiserver_watch_cache_initialization_duration_seconds_bucket`).
- Increase the Prometheus volume from 20 GiB to 30 GiB, and add `retentionSize: 25GB` as a safety net so Prometheus
  deletes old blocks before the disk fills, alongside the existing 10-day time-based retention.
- Remove the `controller_ips` variable and its data source, which were only used for the disabled scrapes.

## Alternatives considered

**Add the five histograms to `k3s_metric_drops` but keep all five scrapes.** This would have cut about a quarter of
the series but left the fundamental 5× duplication in place. The next new histogram would bring the problem back, and
every Renovate bump risks adding more.

**Increase the volume without reducing series.** Treats the symptom, not the cause. The volume was filling because we
were storing far more data than necessary.

**Scrape one port and relabel to multiple jobs.** This would preserve the per-component `job` labels that
kube-prometheus-stack's default dashboards expect, but adds complexity for dashboards we rarely look at. On k3s, the
per-component view is already misleading because they're all one process.

## Consequences

- The chart's built-in dashboards for the scheduler, controller manager and kube-proxy will show no data. These were
  already misleading on k3s (showing the same data as the API server dashboard) and nothing references them in our
  alerts or custom dashboards.
- No alerts or recording rules reference `job="kube-scheduler"`, `job="kube-controller-manager"` or
  `job="kube-proxy"`, so nothing breaks.
- Expected series reduction is roughly 200k (from 526k to about 330k), which should bring steady-state volume usage
  well under 20 GiB, with the new 30 GiB volume giving comfortable headroom.
- If we ever move off k3s to a distribution where these components run as separate processes, re-enable the scrapes and
  restore the `controller_ips` variable.
- The `retentionSize` safety net means Prometheus will start deleting data earlier than 10 days if the volume fills
  unexpectedly (e.g. a cardinality explosion), rather than running out of disk.
- The PVC resize from 20 GiB to 30 GiB applies to the StatefulSet's `volumeClaimTemplate`. Longhorn supports online
  volume expansion, but the existing PVC will need to be patched or the StatefulSet recreated — check the testlab
  first.

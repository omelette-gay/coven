# Resource requests

Every container should set CPU and memory requests. The scheduler places pods by what they request, not what they
use, so with only two nodes a pod with no requests can land on a node that's already full and starve everything else
on it. Set them with the chart's own `resources` value, sized from what the container has actually used rather than
guessed:

- **Memory request**: the p95 working set without active page cache, plus about 20% headroom. The working set includes
  files the container has read more than once, which the kernel can reclaim, so it overstates what a container that
  reads a lot of files needs.
- **CPU request**: the p95 usage, and at least `10m`.

Almost everything runs on strix ([placement](./cluster-overview.md#placement)), so strix is where room runs out. In December 2026, after
moving everything there, its pods requested 35 GiB of its 64 GiB allocatable memory (54%) and 4.8 of 12 CPUs. The
memory that isn't requested is also strix's page cache, which keeps the volumes (all local now) fast. If it gets
tight, let more stateless workloads tolerate grimhilde's taint rather than squeezing requests.

Prometheus keeps 10 days of metrics, so use all of it, and make sure it covers the busy times (backups and Renovate
updates). Query it in Grafana Explore, or through the port-forward in
[diagnosing issues](./diagnosing-issues.md#port-forwards):

| Question                                         | PromQL                                                                                                                                         |
|--------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------|
| p95 memory working set of each container without active page cache, in MiB | `max by (pod, container) (quantile_over_time(0.95, (container_memory_working_set_bytes{namespace="<namespace>", container!=""} - container_memory_total_active_file_bytes{namespace="<namespace>", container!=""})[10d:5m])) / 2^20` |
| p95 CPU of each container, in millicores         | `max by (pod, container) (quantile_over_time(0.95, rate(container_cpu_usage_seconds_total{namespace="<namespace>", container!=""}[5m])[10d:5m])) * 1000` |

Limits are deliberately left off:

- **No CPU limits.** A CPU limit throttles the container even when the node has CPU to spare, which shows up as slow
  responses and failing probes rather than anything obvious. Requests already share CPU fairly when a node is busy.
- **No memory limits by default.** A limit protects the node from a runaway container, but the container is OOM-killed
  as soon as it reaches it, and a limit sized from today's usage is easy to outgrow. Without one, a container can use
  memory the node has free, and when the node runs short, the containers furthest over their requests go first. Set a
  limit only where the software sizes itself to it (the size of Loki's memcached caches, for example), or where it runs
  code that users supply (Grist's formulas), with the request as the floor.

**Check capacity per node, not for the cluster as a whole.** grimhilde has 32 GB of memory and strix 64 GB, and many
pods can only run on one of them: anything pinned to `xdc` (Traefik, outbound mail, the game servers), each CNPG
database's primary and replica (kept in different locations), and apps that run in the same location as their
database's primary. A pod that doesn't fit stays `Pending`.

Not everything fits on grimhilde, and most pods don't tolerate its taint anyway, so while strix is rebooting they wait
for it. That's accepted: public sites and game servers are down then anyway, as Traefik and the load balancer only run
on strix. For the same reason, `KubeMemoryOvercommit` is turned off. It fires whenever everything's requests wouldn't fit after losing the
biggest node, which on coven is always. `KubePodNotReady` still warns about a pod left `Pending` for 15 minutes.

To see what each node has left:

```shell
kubectl describe nodes | grep -A 8 'Allocated resources'
```

or, as a fraction of each node's allocatable memory (use `pod_cpu` and `resource="cpu"` for CPU):

```promql
sum by (node) (cluster:namespace:pod_memory:active:kube_pod_container_resource_requests)
  / on (node) kube_node_status_allocatable{resource="memory"}
```

When adding a workload, start from the chart's suggested resources or what it used on the testlab, check the node it
will run on has room, and resize from Prometheus once it has run on coven for a week. `ContainerMemoryAboveRequest`
fires when a container's weekly p95 is well above its request, as a prompt to resize it. Containers with no requests
at all show up in Trivy's reports instead. Self-deploying apps set their own requests in their own repos (see
[deploying apps](./deploying-apps.md#resource-requests)); their namespaces have no default requests.

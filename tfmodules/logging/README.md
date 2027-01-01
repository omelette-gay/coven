# Logging

Installs [Loki](https://grafana.com/oss/loki/) in single-binary mode, with its logs in a RustFS object store (the
[object-store](../object-store/) module), and [Alloy](https://grafana.com/oss/alloy/) on every node, which sends pods'
logs, the systemd journal, Kubernetes events and the API server's audit log to Loki. Adds Loki to Grafana as a data
source (a ConfigMap Grafana's sidecar reads at startup; the `grafana_datasource_data` output lets the platform stack restart Grafana when it changes).
Called by the platform stack.

Traefik's access logs get their own `log_type="access"` stream, with a `host` label for each site that matched a router.
The "Web traffic" dashboard (`dashboards/web-traffic.json`, provisioned as a ConfigMap that Grafana's dashboard
sidecar picks up without a restart) is built on them. To change it, edit it in Grafana and export the JSON back here.

The API server's audit log (`/var/log/kubernetes/audit/audit.log` on the controller, written by k3s as set up in
`roles/omelette.k3s-audit-log`) is `job="kubernetes-audit"`, one stream with its fields in the JSON line. The
"Kubernetes API audit" dashboard (`dashboards/kubernetes-audit.json`, provisioned the same way as the web traffic one)
shows changes by user and denied requests.

Alerts on logs are LogQL rules in [values/rules/](./values/rules/), one file per rule group. Loki's ruler evaluates them
and sends them to the same Alertmanager as Prometheus's. To add one, add a file: Loki's sidecar picks it up from a
ConfigMap without a restart. Prometheus's alert relabelling doesn't apply to them, so they have no `location`, `part_of`
or `chain` labels. Our own alerts about Loki itself are Prometheus rules, in
[kube-prometheus-stack](../kube-prometheus-stack/), and the Loki chart brings the rest.

Logs are kept for 12 weeks. Loki's volume isn't backed up, as losing logs is acceptable.

Alloy skips Trivy's scan pods: their output is the scan report as compressed base64, which ends up in a
`VulnerabilityReport` anyway. The operator logs the end of a failed scan's output itself (`Scan job container`).

`required_node_labels` keeps Loki, its gateway, its caches and its object store on nodes with those labels. On coven
that's strix, so logging keeps working there when the WireGuard link is down (see
[the cluster overview](../../docs/cluster-overview.md#nodes)). Alloy and Loki's canary run on every node regardless.

A NetworkPolicy only lets in Alloy, Grafana, Prometheus and Loki's own pods. Anything else that needs to
read or send logs has to be added to it. `kubectl port-forward` still works.

## When Loki can't be reached

grimhilde's Alloy can't reach Loki while the home link is down, and neither node's can while Loki itself is down. Alloy
keeps retrying (`max_backoff_retries = 0`) rather than dropping logs, and keeps its read positions on the node, in
`/var/lib/alloy`. Tested on the testlab with Loki unreachable for 35 minutes, nothing was lost or duplicated, and Alloy
caught up within a minute of Loki coming back. In more detail:

- Alloy keeps reading for about the first 10 minutes, until its queue in memory is full, then stops reading until it
  can send again. Everything after that waits in the log files and the journal.
- **If Alloy restarts during the outage, what it had read but not sent is lost**, as it saves its read positions when
  it reads, not when Loki accepts the logs. That's up to the first 10 minutes or so of the outage. Alloy's write-ahead
  log would fix this, but it's experimental; we'll revisit it when it's stable.
- **Log files the kubelet rotates while Alloy has stopped reading are lost**: Alloy only reads each container's current
  file, and doesn't go back to rotated ones. So the kubelet rotates at 100Mi rather than 10Mi (`kubelet-arg` in each
  host's inventory), which takes days for most containers and hours for the chattiest.
- Logs of pods deleted while Alloy has stopped reading are lost with their files. Pods on grimhilde can't be deleted
  while the link is down, so in practice this only affects short-lived pods on strix while Loki is down.
- Loki refuses entries more than 7 days old, or more than an hour older than the newest one it has for that stream.
  Alloy sends each stream in order, so only the 7-day limit matters for catching up.

`AlloyDroppingLogs` fires if Alloy drops logs that Loki refuses. It can't see what a restart loses.

# kube-prometheus-stack

Installs [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack)
(Prometheus, Alertmanager, Grafana, node-exporter and kube-state-metrics), plus the blackbox exporter and helm-exporter.
Called by the bootstrap stack.

## Values

The chart's values are split by section in [values/](./values/): Grafana, Prometheus, node-exporter, Alertmanager and
kube-state-metrics each have a file, and the k3s components are in `main.tf`. k3s runs the API server, scheduler,
controller manager and kube-proxy in one process, so they all expose the same metrics. We scrape them once through the
API server job, plus the kubelet for its own metrics (cAdvisor, probes, resource) and CoreDNS which is a separate pod.
The scheduler, controller manager and kube-proxy scrapes are disabled (see [ADR 012](../../docs/adr/012-scrape-k3s-shared-metrics-once.md)).
High-cardinality histograms we don't use are dropped from the remaining scrapes. Alerts and dashboards have folders of
their own (below). Helm merges all the values in order, and no two set the same key (the Grafana file and the dashboards
both set keys under `grafana`, but different ones).

`required_node_labels` keeps Prometheus and Alertmanager on nodes with those labels. On coven that's strix, so alerts
still go out when the WireGuard link is down (see [the cluster overview](../../docs/cluster-overview.md#nodes)).

## Alerts

Our own alert rules are in [values/alerts/](./values/alerts/), one file per rule group. Each file is a
`PrometheusRule` spec (`groups: [...]`), and its name (without `.yaml`) becomes the group's key in
`additionalPrometheusRulesMap`. To add alerts, add a file. Alerts that come with a chart, such as Loki's, stay in that
chart.

Alertmanager's NetworkPolicy only lets in Prometheus, Grafana and Loki, whose ruler sends alerts on logs.
`kubectl port-forward` still works.

Alert chains are in [values/chains/](./values/chains/), one file per chain, named after it. Each lists the chain's
`causes`, the alerts `grouped` with them in Discord, and the alerts it `inhibits` while a cause fires, each set with
the labels that must match (`scope`) or none. An entry in `causes` or `grouped` is an alert name, or
`{ alert: <name>, labels: { <label>: <value> } }` to take that alert only where it has those labels. An alert can only
be in one chain's `causes` or `grouped`, and the plan fails if it's in two. `main.tf` turns the files into alert
relabelling, which adds `chain` and `chain_role` (and `location`, from the node name) as Prometheus sends alerts, and
into inhibit rules after the severity ladder in `values/alertmanager.yaml.tftpl`. To add a chain, add a file. A chain
only inhibits alerts that repeat its cause, never one that something is down for users (unless the cause already means
it is) or that needs a human: see [ADR 014](../../docs/adr/014-group-and-inhibit-knock-on-alerts-through-alert-chains.md).

`promtool` tests and Prometheus's `ALERTS` series don't see the labels relabelling adds, so check a chain in the
testlab's Alertmanager with synthetic alerts. Port-forward it (`kubectl -n monitoring port-forward
svc/kube-prometheus-kube-prome-alertmanager 9093`), post alerts with the labels Prometheus would send, including
`chain` and `chain_role` for the chain's own alerts, then see which are suppressed and how they're grouped:

```shell
now=$(date -u +%Y-%m-%dT%H:%M:%SZ); end=$(date -u -d '+5 min' +%Y-%m-%dT%H:%M:%SZ)
curl -s -XPOST -H 'Content-Type: application/json' http://localhost:9093/api/v2/alerts -d '[
  {"labels": {"alertname": "NodeCordoned", "chain": "node-maintenance", "chain_role": "cause", "node": "a.gs.example", "severity": "info", "test": "chain"}, "startsAt": "'$now'", "endsAt": "'$end'"},
  {"labels": {"alertname": "KubeNodeNotReady", "node": "a.gs.example", "severity": "warning", "test": "chain"}, "startsAt": "'$now'", "endsAt": "'$end'"}
]'
curl -s 'http://localhost:9093/api/v2/alerts?filter=test="chain"' | jq '.[] | {alert: .labels.alertname, state: .status.state}'
curl -s 'http://localhost:9093/api/v2/alerts/groups?filter=test="chain"' | jq '.[] | {labels, alerts: [.alerts[].labels.alertname]}'
```

The testlab has no Discord `AlertmanagerConfig`, so the chain route isn't there: inhibition can be checked as it is,
but grouping needs a temporary copy of the route with a receiver that sends nowhere. They expire at `endsAt`.

[tests/](./tests/) has `promtool` unit tests, one file per rule file, for the rules whose thresholds were chosen from
real data or whose expressions could break without anyone noticing (e.g. ones with joins). A simple threshold doesn't
need one. CI runs them on every pull request. To run them yourself, from the repo root:

```shell
promtool test rules tfmodules/kube-prometheus-stack/tests/*.test.yaml
```

## Dashboards

Dashboards that Grafana downloads (from grafana.com by `gnetId`, or by `url`) are in
[values/dashboards/](./values/dashboards/), grouped into files by what they're for. Each file is a map of dashboards in
the Grafana chart's `dashboards` format, and `main.tf` makes a dashboard provider for each file, named after it (without
`.yaml`). The dashboards all appear in Grafana's General folder. To add a dashboard, add it to a file, or add a file.
Dashboards that come with a chart, or that an app ships as a labelled ConfigMap, are loaded by Grafana's sidecar instead
(see Grafana below).

## CRDs

The chart doesn't install the Prometheus Operator's CRDs (`crds.enabled: false`). The bootstrap stack installs them from
the `prometheus-operator-crds` chart first, as Longhorn needs them before this chart can have its volumes. They must never
be older than this chart's operator: Renovate puts major updates to the two in one pull request (see ADR 002).

## Grafana

Grafana logs people in through Keycloak only. Its client and the `grafana-keycloak-creds` Secret are made by the platform
stack; until then the Secret is missing and SSO doesn't work, but Grafana still starts. Grafana reads the Secret when it starts; the platform stack
restarts it when the client secret rotates.

Grafana's sidecars provision dashboards, datasources, alerts and notifiers from labelled ConfigMaps in any namespace,
but never from Secrets: as Grafana is reachable from the internet, its service account can't read them. The chart's
ClusterRole, which allows Secrets in every namespace whenever a sidecar is on, is turned off (`rbac.create: false`), and
`extraObjects` makes a ClusterRole for ConfigMaps only and binds Grafana's service account to it. Anything secret that a provisioning file needs goes into the pod as an environment
variable instead, which the file refers to, as the Discord contact point does with `$DISCORD_WEBHOOK_URL`.

Grafana keeps everything in a PostgreSQL cluster of its own (`grafana-db`, run by CloudNativePG and installed with the
`cluster` chart, like Keycloak's), so its pod has no volume. A deploy is a rolling update: the new pod starts and passes
its readiness check before the old one stops, so Grafana stays up. For a moment both pods run against the same database,
and both run the file provisioner. The database is backed up to GCS with the rest of coven's Postgres databases
(`backup_bucket`, null on the testlab), using the Secret the platform stack syncs from Vault.

Everything we use is provisioned from files, ConfigMaps and the chart's values, so the database can be thrown away and
Grafana started on an empty one. That is the fix when a chart changes a provisioned dashboard's UID and leaves duplicates
Grafana won't delete.

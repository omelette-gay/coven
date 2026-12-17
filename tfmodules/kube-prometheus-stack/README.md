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

Alert chains are in [values/chains/](./values/chains/), one file per chain, named after it. Each lists the chain's
`causes`, the alerts `grouped` into the same Discord message, and the alerts it `inhibits` while a cause fires, each
set with the labels that must match (`scope`) or none. `main.tf` turns them into alert relabelling, which adds `chain`
and `chain_role` (and `location`, from the node name) as Prometheus sends alerts, and into inhibit rules after the
severity ladder in `values/alertmanager.yaml.tftpl`. `promtool` tests and the `ALERTS` series don't see the added
labels. To add a chain, add a file.

[tests/](./tests/) has `promtool` unit tests for the rules whose thresholds were chosen from real data, one file per
rule file. Run them from the repo root before changing those rules (CI doesn't run them):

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

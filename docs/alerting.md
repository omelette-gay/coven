# Alerting

How alerts reach us, why some are held back, how to silence one, and what a new rule needs. To investigate an alert, see
[diagnosing issues](./diagnosing-issues.md).

## How alerts reach us

- Alert rules are Prometheus rules. Our own rules are defined in `additionalPrometheusRulesMap` in
  [tfmodules/kube-prometheus-stack/values/alerts/](../tfmodules/kube-prometheus-stack/values/alerts/) (one file per group);
  others come with the kube-prometheus-stack defaults and with charts that ship their own `PrometheusRule`s (e.g.
  Loki). Prometheus picks up `ServiceMonitor`, `PodMonitor`, `Probe` and `PrometheusRule` resources from every
  namespace.
- Alerts on logs are LogQL rules in [tfmodules/logging/values/rules/](../tfmodules/logging/values/rules/), which Loki
  evaluates and sends to the same Alertmanager.
- Alertmanager sends all alerts to Discord, grouped by `namespace` and `alertname`, with a repeat interval of 7 days.
  Alerts that belong to a chain (a cause and its knock-ons, such as `site-unreachable`) are grouped by `chain` instead.
  Prometheus adds the `location`, `chain` and `chain_role` labels as it sends alerts, from the chain files in
  [values/chains/](../tfmodules/kube-prometheus-stack/values/chains/). A severity ladder
  (critical > error > warning > info) and the chains inhibit knock-on alerts; see
  [inhibited alerts](#inhibited-alerts). Grafana-managed alerts also go to the same Discord
  channel.
- The Discord messages use our own templates (see the
  [platform stack's README](../tfmodules/stack-platform/README.md#discord-messages)). Each shows the alert's severity
  and name, its `summary` and `description`, the labels that identify the affected thing, and links to Grafana, the
  dashboard and the runbook.
- The always-firing `Watchdog` alert is the exception: Alertmanager sends it every minute to
  [this-is-fine](../tfmodules/this-is-fine/) on grimhilde instead, as a heartbeat. If the heartbeats stop for 5
  minutes, this-is-fine posts to Discord itself, so we hear when strix, Prometheus, Alertmanager or the WireGuard link
  stops, which nothing else would tell us. **Never silence `Watchdog`**: that stops the heartbeats too.
- Host-level metrics that aren't available from a normal exporter are written by systemd timers into
  `/run/node-exporter/*.prom` on each host and read by node-exporter's textfile collector (`node_reboot_required`,
  `wireguard_*`, `k3s_datastore_backup_*`).

## Inhibited alerts

Some alerts are held back while another one is firing, so one problem doesn't send a dozen messages.

- **Severity ladder**: critical > error > warning > info. While an alert fires at one severity, the same alert (equal
  `namespace` and `family`) at a lower severity is inhibited. `family` is the alert's name, without `Warning` or
  `Critical` for CNPG's pairs, so `CNPGClusterLowDiskSpaceCritical` holds back `CNPGClusterLowDiskSpaceWarning`.
- **`InfoInhibitor`**: from kube-prometheus-stack. It holds back `info` alerts in a namespace where nothing more severe
  is firing, apart from `NodeCordoned`.
- **Chains**: a chain is a cause and its knock-ons, such as `site-unreachable`. Alerts that belong to exactly one chain
  have a `chain` label and are grouped by `chain`: the first alert goes out on its own, and updates about five minutes
  apart list the whole chain, with `chain_role: cause` alerts first. Alerts that are knock-ons in several chains don't
  get a `chain` label. They are inhibited while a cause fires instead.

A chain only inhibits alerts that repeat its cause, such as lost redundancy, which losing one of two nodes always sets
off. It never inhibits an alert that something is down for users, such as `HttpProbeFailed`, unless the cause already
means that thing is down (every site is down when Traefik is), or one that needs a human, such as `VaultIsSealed`: a
missed alert is worse than a noisy outage. Where an inhibited alert can be scoped to the cause (by `location` or
`node`), it is. Unscoped ones are held back for the whole cluster while the cause fires, however long that is.
[ADR 014](./adr/014-group-and-inhibit-knock-on-alerts-through-alert-chains.md) says why.

Inhibition only applies while the cause is firing. A knock-on that fired before the cause, such as an alert on a node
that went down a minute earlier, may already have been sent. An inhibited alert can still inhibit others: during a
reboot, `NodeCordoned` holds back `LocationUnreachable`, which still holds back the site chain's alerts.

To see what's inhibited, use Grafana's Alerting → Alert groups, choosing the Alertmanager data source: inhibited alerts
show as suppressed. Or use the Alertmanager API through a [port-forward](./access.md#port-forwards):

```shell
curl -s http://localhost:9093/api/v2/alerts | jq '.[] | select(.status.inhibitedBy | length > 0) | {alert: .labels.alertname, labels, inhibitedBy: .status.inhibitedBy}'
```

Each chain is a file in
[tfmodules/kube-prometheus-stack/values/chains/](../tfmodules/kube-prometheus-stack/values/chains/), which lists its
causes, the alerts grouped with them and the alerts it inhibits. The module's `main.tf` turns them into the alert
relabelling and into inhibit rules, which go after the severity ladder in `inhibit_rules` in
[alertmanager.yaml.tftpl](../tfmodules/kube-prometheus-stack/values/alertmanager.yaml.tftpl). The route that groups
chains is in the `AlertmanagerConfig` in [monitoring.tf](../tfmodules/stack-platform/monitoring.tf).

## Acknowledging an alert: silences

A silence is how we acknowledge an alert we know about and aren't going to fix straight away. It stops the
notifications, and the alert stays visible in Grafana as silenced.

1. In Grafana (https://monitoring.coven.omelette.gay), open **Alerting → Silences** and choose the **Alertmanager**
   data source, as silences made against Grafana's own Alertmanager don't affect ours. The alert's **Alerts in
   Grafana** link in Discord opens its group, and **Silence** there fills in the matchers.
2. Match as narrowly as you can: `alertname` plus the labels that identify the affected thing (such as `namespace` and
   `release`), so that the same alert for something else still comes through.
3. Set an **expiry** for when you expect it to be fixed (a day or a week, not months), so that it comes back if it
   isn't.
4. Put a **comment** that links the issue or pull request tracking the fix, for example "Waiting for the k3s release
   with the fix, see #213" for `HelmReleaseUpgradeLoop`. A silence with no link is hard to tell from one nobody
   remembered to remove.

**Never silence `Watchdog`**: that stops the heartbeats to [this-is-fine](#how-alerts-reach-us) too. As
with anything else that changes state, agents propose a silence rather than creating one.

## Writing a rule

- Give every rule a `summary` and `description`, and a `runbook_url` (a section of
  [diagnosing issues](./diagnosing-issues.md)) and `dashboard_url` where they help.
- The [kube-prometheus-stack README](../tfmodules/kube-prometheus-stack/README.md#alerts) covers where rules and chains
  go, how to test them, and which need a test.
- Rules on logs go in the [logging module](../tfmodules/logging/README.md). They don't get the labels that relabelling
  adds (`location`, `part_of` and `chain`), as Loki sends them to Alertmanager itself.

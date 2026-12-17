# 014: Group and inhibit knock-on alerts through alert chains

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-17 |
| **Related** | #229, #287, #288, #290; [chain files](../../tfmodules/kube-prometheus-stack/values/chains/); [inhibited alerts](../diagnosing-issues.md#inhibited-alerts); ADR 011; ADR 013 (#273) |

## Context

When one thing breaks, several alerts fire, and each arrives as its own Discord message. When the home internet
connection drops, `WireguardPeerDown`, grimhilde's `NotReady`, Longhorn, CNPG and probe alerts all fire separately,
and the cause isn't always the first to arrive. Rebooting both nodes on 2026-12-07 sent about nine different alerts in
ten minutes.

Some of this comes from how coven is built. It's one k3s cluster stretched across a home internet connection, with
storage and databases replicated over a WireGuard tunnel. That's unusual: k3s's own guidance on
[distributed clusters](https://docs.k3s.io/networking/distributed-multicloud) warns that latency between nodes can
affect the cluster's health, and ADR 013 moves most workloads to strix because of it. With two nodes, losing either
one sets off every alert that says we've lost redundancy.

Alertmanager has two tools for this. Inhibition holds back one alert while another fires: its
[documentation's example](https://prometheus.io/docs/alerting/latest/alertmanager/#inhibition) is muting a cluster's
other alerts while the cluster is unreachable, which is a common pattern for multi-site setups. Grouping sends several
alerts in one message, and updates it as more arrive. The kube-prometheus-stack chart only inhibits between severities
of the same alert (plus its `InfoInhibitor`) and groups by `namespace`; our Discord route groups by `namespace` and
`alertname`. Our rules don't share the labels needed to tie a cause to its effects: `WireguardPeerDown`'s `instance` is
strix, the side that noticed, and most alerts have no node or site.

The usual advice is symptom-based alerting: notify on what users see, and treat causes as context on dashboards. We
have no pager, and two people read Discord, so Discord is both the pager and the queue. Every alert goes there, and
severity only changes the emoji. That makes cutting repeats more valuable to us than it would be with a pager.

## Decision

**A chain is a cause and its knock-on alerts, defined in one file per chain** in
`tfmodules/kube-prometheus-stack/values/chains/`. Each file lists the chain's `causes`, the alerts `grouped` with them,
and the alerts it `inhibits` while a cause fires, each set with the labels that must match (`scope`) or none. A cause
or grouped alert can be limited to certain label values (Loki's RustFS store, not all six). Terraform turns the files
into:

- **Prometheus alert relabelling**, which adds `chain` and `chain_role: cause` as alerts are sent, and `location` (the
  site, from the node name) unless the rule set one. Upstream rules are relabelled, not forked.
- **Alertmanager inhibit rules**, after the severity ladder (critical > error > warning > info, each inhibiting the same
  alert at the severities below it; the chart's default extended to `error`).

The Discord `AlertmanagerConfig` has one extra route, which groups anything with a `chain` label by `chain`. The first
alert goes out on its own after Alertmanager's 30 seconds' wait, and updates at most every five minutes list the
whole chain, causes first.

**What a chain may inhibit:** only alerts that repeat its cause, such as the alerts that say we've lost redundancy,
which losing one of two nodes always sets off, or that something on the missing node can't be reached. Never an alert
that something is down for users (such as `HttpProbeFailed`), unless the cause already means that thing is down (every
site is down when Traefik is), and never one that needs a human (such as `VaultIsSealed`). Where an inhibited alert
can be scoped to the cause, by `location` or `node`, it is. **A missed alert is worse than a noisy outage.**

**An alert can be in only one chain's causes or grouped**, because it can only have one `chain` label. The plan fails
if one is in two. Alerts that are knock-ons in several chains are inhibited where the rule allows it, and otherwise
left alone. Grouping is how a chain shows alerts that all matter: Loki's RustFS drive timeouts, Loki failing to flush
chunks and Alloy dropping logs each say something is broken, so none can be inhibited, but they're one problem.

**Causes must fire before their knock-ons**, as inhibition only applies while the cause is firing. So:

- `LocationUnreachable` (node-exporter's `up` at a site, `for: 1m`) is the cause for a site, because
  `WireguardPeerDown` takes 5 to 7 minutes.
- `NodeCordoned` (`kube_node_spec_unschedulable`) is the cause for planned maintenance. A drain cordons the node, and
  `rolling-reboot.yml` uncordons it once it's Ready again, so the cordon covers the drain and reboot. It's an info
  alert, and exempt from `InfoInhibitor`, so it's the message about a reboot. It becomes a warning after 30 minutes:
  the playbook's drain times out then and leaves the node cordoned.

## Alternatives considered

- **Fork the upstream rules to add the labels we need.** Relabelling covers everything except joins to other metrics,
  and forked rules miss upstream fixes. If an alert ever needs a join (such as pod alerts with their node), we can fork
  that one.
- **Write the inhibit rules by hand.** That's where they started, in the `AlertmanagerConfig`. It split each chain
  across the bootstrap and platform stacks, which had to be kept in step. Generating them from chain files isn't a
  standard practice, but it's a thin layer over the standard mechanism.
- **Have `rolling-reboot.yml` create a silence.** Silences, or mute time intervals, are the usual tool for maintenance.
  But the playbook would have to reach Alertmanager's API from wherever it runs and clean up when it fails, a silence
  hides everything it matches rather than only the listed alerts, and the playbook would need its own copy of which
  alerts a reboot sets off. The cordon also covers drains done by hand.
- **Have the playbook post a maintenance alert to Alertmanager.** The same API access and clean-up, and
  [API clients have to keep re-sending](https://prometheus.io/docs/alerting/latest/alerts_api/) an alert for it to
  stay active.
- **Inhibit everything a site outage or reboot sets off, including probe and pod alerts.** Quieter, but a home outage
  can last hours, and anything that broke on strix meanwhile would wait for it. Once ADR 013 is in place, public
  workloads run on strix, so their failing during a grimhilde outage or reboot is a real problem.
- **Enforce the labels with an admission policy in Warn mode.** Nothing would show us the warnings.
- **Rely on inhibition alone, without grouping.** Closer to the usual practice, but it does nothing for chains whose
  alerts all matter, and a site outage would send each cause separately.
- **Send cause-type alerts to dashboards only**, as symptom-based alerting suggests. Without a pager, Discord is where
  we'd look for them anyway.

## Consequences

- A home-site outage sends `LocationUnreachable` within a couple of minutes, then an update listing the chain, plus the
  alerts that matter to users, instead of everything separately.
- A grimhilde reboot sends `NodeCordoned` instead of its node and lost-redundancy alerts. It doesn't cover the rest of
  a rolling reboot: after the playbook uncordons a node, Longhorn rebuilds its replicas over the tunnel and the
  playbook moves CNPG replicas back, so Longhorn and CNPG alerts can still arrive between the two nodes' reboots.
- A strix reboot gets nothing from this. Prometheus and Alertmanager only run on strix, so nothing is evaluated or
  sent while it's drained and rebooting, this-is-fine says the heartbeats stopped (ADR 011), and strix's knock-ons are
  evaluated after it's uncordoned, with nothing to inhibit them. `NodeCordoned` for strix may be sent before they stop
  and then never resolve in Discord.
- Probe failures and pod alerts for anything on grimhilde still arrive separately during a home-site outage. ADR 013
  makes that rare for public workloads. Home Assistant reporting itself down is true and does no harm.
- Inhibited alerts are only delayed: anything still firing when the cause ends is sent then. They're visible meanwhile
  in Grafana and through Alertmanager's API. An inhibited alert can still inhibit others, so a reboot's
  `LocationUnreachable` still holds back the site chain's alerts.
- Unscoped inhibition holds alerts back for the whole cluster for as long as the cause fires. A long home outage, a
  node left cordoned, or node-exporter alone crashing on grimhilde (which fires `LocationUnreachable` with no real
  outage) holds back `TargetDown` and the Longhorn and CNPG alerts everywhere. `NodeCordoned`'s warning after 30
  minutes catches the forgotten cordon. A slow but healthy reboot can also reach it.
- Scoped inhibition fails open only while every cause carries its scope label. Alertmanager treats a label missing on
  both alerts as equal, so a cause without its scope label would inhibit every target that also lacks it. Today's
  causes all have theirs.
- Unplanned short outages, such as grimhilde's minute on 2026-12-12, still send several alerts: `LocationUnreachable`
  doesn't fire that fast, and there's no cordon.
- The labels chains depend on (`location`, `chain`, `chain_role`) are added by relabelling, so `promtool` tests and
  Prometheus's `ALERTS` series don't see them. The module's README says how to check a chain with synthetic alerts in
  the testlab's Alertmanager.
- Adding a chain means adding a file, and following the rule on what it may inhibit.

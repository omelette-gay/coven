# 015: Run CoreDNS from its Helm chart, installed by k3s, with one replica per location

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-18 |
| **Related** | #274, #272, [ADR 011](./011-watch-alerting-with-our-own-dead-mans-switch-on-grimhilde.md), [roles/omelette.coredns](../../roles/omelette.coredns/) |

## Context

k3s runs one CoreDNS replica, which can be on either node. Whichever side of the WireGuard link it isn't on loses DNS
when the link drops: when it's on grimhilde, that's Prometheus, Alertmanager, outbound mail and every public site on
strix; when it's on strix, it's the dead man's switch (ADR 011) and Home Assistant. Once grimhilde is tainted (#272),
k3s's CoreDNS, which only tolerates `CriticalAddonsOnly` and `control-plane`, couldn't run there at all.

We want one replica per location (`topology.kubernetes.io/zone`), tolerating the location taint, with each location's
lookups answered by its own replica (`trafficDistribution: PreferSameZone` on the `kube-dns` Service).

k3s deploys CoreDNS from a packaged manifest, not a `HelmChart`, so `HelmChartConfig` can't change it. k3s re-applies
that manifest on every start with a three-way merge from what it last applied. We tested patching it on the testlab:
`replicas` and `trafficDistribution`, which the manifest doesn't set, survived a k3s restart, but an extra toleration
was removed, because `tolerations` is replaced as a whole list.

## Decision

Ansible (`roles/omelette.coredns`) puts two files in k3s's manifests directory on the controller:

- `coredns.yaml.skip`, which stops k3s applying its packaged CoreDNS but leaves what it deployed in place.
- A `HelmChart` for the upstream `coredns` chart, which k3s's helm-controller installs. It uses the same names,
  selectors and cluster IP as k3s's CoreDNS, and `takeOwnership: true`, so on an existing cluster Helm adopts k3s's
  objects in place, with no more than a second or two of failed lookups while the old pod is replaced.
  `bootstrap: true` runs the install job on the host network, so it pulls the chart using the host's DNS on a new
  cluster.

## Alternatives considered

- **Patching k3s's CoreDNS in place.** The toleration doesn't survive a k3s restart (see above).
- **`disable: [coredns]` and a `helm_release` in the bootstrap stack**, as #274 first proposed. Disabling deletes k3s's
  objects, and the replacement can't run alongside them because it needs the same cluster IP. Until Terraform
  installs it nothing resolves, including the names Vault needs to check CI's and our logins, so neither CI nor we could
  log in to finish the job. A new cluster would also have no DNS until the bootstrap stack ran, with every other module
  depending on CoreDNS.
- **Running the chart alongside k3s's CoreDNS under new names**, then deleting k3s's. Unnecessary, as the chart's
  selector and names can be set to match k3s's, so it adopts them in place.

## Consequences

- DNS is there from k3s's first start on a new cluster, before Terraform runs, as it was with k3s's CoreDNS.
- CoreDNS no longer updates with k3s. Renovate tracks the chart and image versions in `plays/configure-hosts.yml`, and
  they deploy when `configure-hosts.yml` runs.
- Never add `coredns` to k3s's `disable` list: that deletes the objects the chart adopted. The `.skip` file is enough.
- The chart's default Corefile replaces k3s's. It doesn't serve k3s's `NodeHosts` (node names to IPs), as node names
  are in public DNS, and k3s still writes it into the `coredns` ConfigMap, where it's unused. It caches cluster records
  for 30 seconds where k3s's cached them for 5.
- The replica count has to match the number of locations (`coredns_replicas` in the inventory).

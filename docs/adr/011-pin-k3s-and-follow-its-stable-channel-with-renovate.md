# 011: Pin the k3s version, and have Renovate follow k3s's stable channel

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-08 |
| **Related** | [2026-12-08 incident](../incidents/2026-12-08-helm-deploy-failed-alert-missed-gateway-api-crd-upgrade-loop.md); [#213](https://github.com/omelette-gay/coven/issues/213); [ADR 004](./004-bundle-renovate-updates-weekly.md); [Renovate configuration](../../.github/renovate.json) |

## Context

k3s is installed on the nodes by the `xanmanning.k3s` Ansible role, from
[plays/configure-hosts.yml](../../plays/configure-hosts.yml). We didn't set `k3s_release_version`, so the role looked
up the latest release in k3s's `stable` channel every time it ran, and installed it if it was newer.

The playbook runs on every push to `main`, so k3s was upgraded by whichever merge came first after a new stable release,
whatever that merge was about. On 2026-12-05, two unrelated Renovate pull requests upgraded k3s to v1.37.3+k3s1. That
release brought an upstream bug that left helm-controller retrying a chart upgrade every 6 seconds for days. Nobody knew
k3s had been upgraded, so there was no chance to check its known issues first, and nothing to connect the problem to
afterwards.

Upgrading k3s upgrades Kubernetes, and everything k3s packages: Traefik, CoreDNS, helm-controller, its job image, and
so on. It's one of the biggest changes the cluster gets. Everything else of that size already arrives as a Renovate
pull request.

k3s's `stable` channel is the release its installer uses by default. It usually lags the newest release, and
generally moves on one Kubernetes minor version at a time, which matters because k3s doesn't support skipping one. It's
published as JSON at `https://update.k3s.io/v1-release/channels`, which is also where the role looked it up.

## Decision

**The k3s version is pinned in `plays/configure-hosts.yml`** with `k3s_release_version`, in one place for both coven and
the testlab.

**Renovate raises a pull request when the stable channel moves on**, using a custom datasource that reads the channel's
latest release from `update.k3s.io`. Each k3s upgrade gets its own pull request, like `xanmanning.k3s` (see ADR 004), and
is deployed by the host playbook when it's merged.

Before merging one, read the release notes and the open issues for that release in k3s-io/k3s. Where it's practical,
run the branch against the testlab first.

## Alternatives considered

**Keep following the stable channel without a pin.** No work, but upgrades keep happening as a side effect of
unrelated merges, which is the problem.

**Pin, and follow k3s's GitHub releases.** Renovate supports it without a custom datasource, and offers patches
sooner. But it would offer a new Kubernetes minor version as soon as it's released, before k3s considers it stable. It
can also jump more than one minor version if a pull request is left open, unless we split pull requests by minor
version and merge them in order.

**Pin, and update it by hand.** Nothing would tell us a release is available, so the cluster would fall behind on
security fixes.

**k3s's system-upgrade-controller.** Upgrades k3s from inside the cluster with `Plan` resources. That moves k3s
installation out of Ansible, which configures everything else on the hosts, and adds a controller to run. It doesn't
solve the problem by itself either: it can also follow a channel unattended.

## Consequences

- k3s only changes when a pull request that says so is merged, and its version is in the repo, so rebuilding a node or
  restoring the datastore installs a known version.
- One more Renovate pull request to merge, about monthly. If they're left, the cluster falls behind on k3s's security
  fixes, which it used to get without anyone doing anything.
- Renovate can't get release dates from the channel, so the 3-day `minimumReleaseAge` doesn't apply. The stable channel
  already lags new releases.
- If a pull request is left open while the channel moves on twice, Renovate updates it to the newest release. The stable
  channel usually moves one minor version at a time, but check the pull request doesn't skip one.
- k3s doesn't really support downgrading, so reverting a k3s pull request isn't a reliable rollback. Problems after an
  upgrade still need fixing forward.

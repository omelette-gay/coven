# 011: Watch alerting with our own dead man's switch, this-is-fine, on grimhilde

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-09 |
| **Related** | #224, #233, #235; [this-is-fine](https://github.com/omelette-gay/this-is-fine); [this-is-fine module](../../tfmodules/this-is-fine/) |

## Context

If strix dies, nothing tells us: Prometheus, Alertmanager and outbound mail all run there. The same goes for
Prometheus or Alertmanager stopping, or the route from them to Discord breaking. Alerts just stop arriving, which looks
the same as everything being fine.

Prometheus on strix already notices when home goes away (`WireguardPeerDown`). We needed the other half: something
away from strix that notices when strix's alerting stops. The usual answer is a dead man's switch: Alertmanager sends
the always-firing `Watchdog` alert to it, and it raises the alarm when that stops arriving.

We'd rather not add another third-party service. Discord is already in our alerting chain, and when strix is the
failure, the home internet connection is still up.

## Decision

**Build a small, open-source receiver of our own, [this-is-fine](https://github.com/omelette-gay/this-is-fine), and
run it on grimhilde**, deployed by Terraform like everything else on the cluster:

- Alertmanager sends `Watchdog` to it every minute, with a token, through a route of its own. `Watchdog` goes nowhere
  else, so it never shows up in Discord.
- If no heartbeat arrives for 5 minutes, it posts to Discord directly, using the webhook Alertmanager uses, and says
  when they resume.
- It runs on grimhilde, the other side of the WireGuard link from Prometheus and Alertmanager, so it keeps working when
  they or strix stop.
- Prometheus scrapes it and alerts if it's down, so the watcher is watched too.

It lives in its own repository, with its own image and Helm chart, so it's versioned and tested on its own, and others
can use it.

## Alternatives considered

- **A hosted dead man's switch, such as healthchecks.io or Dead Man's Snitch.** The simplest option, but another
  third-party service to rely on, with its own account and notification setup. Ours reuses the Discord webhook we
  already have.
- **A systemd timer on grimhilde, set up by Ansible.** Fully independent of the cluster, but the webhook URL would have
  to reach the host outside Vault and External Secrets, and something would still have to receive the heartbeats.
- **A small Hetzner Cloud VPS.** No new vendor, but another machine to look after.
- **Self-hosted Healthchecks.** It needs its own database, which would have to keep working while strix is down.
- **prommsd.** It configures heartbeats through annotations on the alerting rule. We wanted a plain receiver, wired in
  only by an explicit Alertmanager route.
- **pingcap/dead-mans-switch.** The right shape, but archived.

## Consequences

- It tests the whole alerting chain, from rule evaluation through Alertmanager's routing and the WireGuard link, not
  just whether strix is up.
- **`Watchdog` must never be silenced.** A silence applies to every receiver, so it stops the heartbeats too, and
  this-is-fine reports them missing.
- We maintain another project, with its own releases. Renovate keeps its dependencies up to date, and its image is
  rebuilt when its base image changes.
- When strix is down, grimhilde's kubelet keeps this-is-fine running and restarts it if it crashes, but nothing can
  reschedule it or change its configuration until strix is back. If grimhilde goes down at the same time, nothing is
  watching.
- It needs the home internet connection to post to Discord. If home and strix both lose their connection, it can't
  tell us.
- Swapping to a hosted service later would be a small change: point Alertmanager's `Watchdog` route at it instead and
  remove the module.

# this-is-fine

Installs [this-is-fine](https://github.com/omelette-gay/this-is-fine), our dead man's switch for the alerting chain,
and sends it Alertmanager's always-firing `Watchdog` alert every minute as a heartbeat. If no heartbeat arrives for 5
minutes, it posts to Discord directly, without going through Alertmanager, and again every 6 hours while they're still
missing, and once more when they resume. Called by the platform stack.

It runs on `required_node_labels`, which on coven is grimhilde, the other side of the WireGuard link from Prometheus and
Alertmanager on strix. So it notices when strix, Prometheus, Alertmanager or the link stops, and can still reach
Discord over the home internet connection. When strix is down, grimhilde's kubelet keeps the pod running and restarts it
if it crashes, but nothing can reschedule it or change its config until strix is back.

- Alertmanager sends `Watchdog` only to this-is-fine, through the `watchdog-heartbeat` AlertmanagerConfig. The Discord
  route in the platform stack leaves it out.
- **Never silence `Watchdog`**: a silence stops the heartbeats too, so this-is-fine reports them missing.
- Alertmanager sends a random token with each heartbeat, generated into Vault at `gitops/this-is-fine-webhook-token`
  (see [generated-secret](../generated-secret/)), so nothing else that can reach the Service can keep the alarm quiet.
- Its NetworkPolicy only lets in Alertmanager and Prometheus.
- It reuses the Discord webhook Secret Alertmanager uses.
- Prometheus scrapes it through the chart's ServiceMonitor. Its alerts are in the kube-prometheus-stack module's
  `values/alerts/this-is-fine.yaml`.

Why we run our own rather than a hosted service: [ADR 011](../../docs/adr/011-watch-alerting-with-our-own-dead-mans-switch-on-grimhilde.md).
See [docs/diagnosing-issues.md](../../docs/diagnosing-issues.md) for what to do when it posts.

# Diagnosing Issues

This is a guide to investigating alerts and errors on the coven cluster. It is written so that an AI agent can follow
it, but humans should find it useful too. Read the [cluster overview](./cluster-overview.md) first for how the cluster
is put together.

## Ground rules

- **Investigate read-only first.** `get`, `describe`, `logs`, `top`, PromQL and LogQL queries are always safe.
  Anything that changes state (deleting pods, scaling, rolling back Helm releases, restarting services, rebooting
  hosts) should be proposed to a human and confirmed before it is done.
- **Never try to unseal or re-initialise Vault.** The unseal keys are stored offline and only humans hold them. If
  Vault is sealed, report it and stop there.
- **Don't run `ansible-playbook` or `terraform apply` against coven.** These deploy from GitHub Actions on merge
  to `main`. A durable fix is a change to this repo (or the app's repo) that goes through a pull request.
- **Remember manual changes get overwritten.** If you change something by hand as a temporary mitigation, say so
  clearly, as the next Ansible/Terraform run may revert it (or fail because of it).
- **Correlate before concluding.** Because the two nodes are joined by a WireGuard tunnel over the internet, one
  network problem can cause a burst of unrelated looking alerts. Look at everything that is firing, not just the
  alert you were given.

## Tools available

| Tool                 | What it's good for                                                     | How to get to it                                       |
|----------------------|------------------------------------------------------------------------|--------------------------------------------------------|
| `kubectl`            | Current state of workloads, events, pod logs                           | `./login.sh --coven`; if Vault/Keycloak is down, `./bootstrap-auth.sh --coven` (see below) |
| `helm`               | Release status and history for anything deployed with Helm              | Uses the same kubeconfig as kubectl                    |
| `kubectl cnpg`       | Status of CloudNativePG Postgres clusters                               | kubectl plugin                                         |
| Prometheus           | Metrics, alert rule definitions, what is currently firing               | port-forward (below)                                   |
| Alertmanager         | Active alerts with all their labels, silences                           | port-forward (below)                                   |
| Grafana              | Dashboards, and Explore for both Prometheus and Loki                    | https://monitoring.coven.omelette.gay (SSO)            |
| Loki                 | Pod logs, host systemd journals, Kubernetes events (kept for 12 weeks)  | Grafana Explore, or port-forward and `logcli`          |
| SSH                  | Host-level issues: k3s itself, WireGuard, disks, OS updates, k3s datastore backups | `ssh strix.xdc.omelette.gay`; grimhilde at 192.168.178.36 from the home network (see below) |
| Traefik dashboard    | Routing problems: which routers/services/middlewares exist and their errors | port-forward (below)                                |
| Longhorn UI          | Volume, replica, node and backup health                                 | port-forward (below)                                   |
| GlitchTip            | Application exceptions from apps that report to it                      | https://errors.omelette.gay                            |
| `git log` on this repo | What changed recently (including Renovate upgrades)                   | Local checkout, or GitHub                              |
| GitHub Actions       | Whether the last Ansible/Terraform deploy succeeded                     | The repo's Actions tab                                 |

### Getting cluster credentials

Use `./login.sh --coven` normally. It gets a short-lived token from Vault after you log in with Keycloak SSO.

The SSO login is interactive. The script opens a browser for a human to sign in to Keycloak, and blocks until they
have. **If you are an AI agent, don't run `login.sh` yourself**; it will hang waiting for a browser login you can't
complete. Check whether credentials are already in place with `kubectl config current-context` (it should be
`coven`) and `kubectl auth can-i get pods -A`. If they aren't, or if commands start failing with `Unauthorized`
because the token has expired, ask a human to run `./login.sh --coven`, then carry on.

If Vault is sealed or Keycloak is down, `login.sh` will fail. In that case use `./bootstrap-auth.sh --coven`
instead. It isn't interactive, but because it gives break-glass credentials, an agent should check with a human
before running it. It SSHes to
strix and copies the k3s admin client certificate into your kubeconfig, so it only needs SSH access to strix. These
credentials are full cluster-admin and don't expire quickly, so treat them as break-glass: use them for the
investigation and go back to `login.sh` once Vault is available. A failing `login.sh` is itself a clue, as it
usually means Vault is sealed (see [`VaultIsSealed`](#vaultissealed)) or Keycloak has a problem, not that the API
server is down. If both are up but Vault rejects the login, see
[Get into Vault when logging in with Keycloak is broken](../README.md#get-into-vault-when-logging-in-with-keycloak-is-broken).

### Reaching the hosts

We normally work from the home network, which can reach both nodes: strix at `strix.xdc.omelette.gay` and
grimhilde directly on the LAN at 192.168.178.36. From anywhere else, grimhilde can only be reached by jumping
through strix (`ssh -J strix.xdc.omelette.gay 192.168.178.36`), and that only works while strix's WireGuard tunnel
is up. GitHub Actions reaches grimhilde through its own WireGuard tunnel to janus. See the
[cluster overview](./cluster-overview.md#how-people-and-automation-reach-the-nodes).

### Port-forwards

None of these are exposed to the internet. Each command blocks while the forward is open.

```shell
# Prometheus - http://localhost:9090
kubectl -n monitoring port-forward svc/kube-prometheus-kube-prome-prometheus 9090:9090

# Alertmanager - http://localhost:9093
kubectl -n monitoring port-forward svc/kube-prometheus-kube-prome-alertmanager 9093:9093

# Loki - http://localhost:3100
kubectl -n monitoring port-forward svc/loki-gateway 3100:80

# Traefik dashboard - http://localhost:8080/dashboard/
kubectl -n kube-system port-forward deployments/traefik 8080:8080

# Longhorn UI - http://localhost:8000/
kubectl -n longhorn-system port-forward svc/longhorn-frontend 8000:80
```

The Traefik dashboard is enabled in "insecure" mode, which is fine as it isn't exposed anywhere other than through a
port-forward.

## A general approach

### 1. Understand the alert

Get the full set of labels for what's firing, as `namespace`, `pod`, `instance`, `node` etc. tell you where to look.
`location`, `part_of`, `family`, `chain` and `chain_role` are added by alert relabelling (`alert_relabelling` in
[the kube-prometheus-stack module](../tfmodules/kube-prometheus-stack/main.tf)) as alerts are sent to Alertmanager, so they show there and in Grafana's Alertmanager view but not in Prometheus's view of the alert:

```shell
curl -s http://localhost:9093/api/v2/alerts | jq '.[] | {alert: .labels.alertname, labels, summary: .annotations.summary, startsAt}'
```

Find the rule's expression. Our own rules are in `additionalPrometheusRulesMap` in
[tfmodules/kube-prometheus-stack/values/alerts/](../tfmodules/kube-prometheus-stack/values/alerts/) (one file per group);
rules on logs are in [tfmodules/logging/values/rules/](../tfmodules/logging/values/rules/), and their expressions are
LogQL, so run them in Loki rather than Prometheus; upstream rules can be found from the cluster:

```shell
kubectl get prometheusrules -A
curl -s http://localhost:9090/api/v1/rules | jq '.data.groups[].rules[] | select(.name=="<AlertName>")'
```

Discord notifications link to the alert in Grafana, and to the rule's `runbook_url` and `dashboard_url` annotations if
it has them. Most of our own rules point `runbook_url` at the matching section below, and upstream kube-prometheus-stack
alerts have their own, which is worth reading. A new alert with a section here should get a `runbook_url` to it.

Then run the alert's expression yourself in Prometheus to see the current value and which series are involved.

### 2. Work out what changed

Most incidents follow a change. Check:

- `git log --since="3 days ago" --oneline` in this repo, especially Renovate chart bumps (`Update Helm release ...`)
- Whether the last GitHub Actions deploys (Ansible and Terraform) succeeded
- `helm -n <namespace> history <release>` for the affected release
- For self-deployed apps, recent deploys in the app's own repo
- Whether a node has recently rebooted or had OS updates (`uptime`, `dnf history` on the host)
- Whether backup credentials have just been rotated (every 30 days by Terraform)
- Who or what changed something in the cluster, in the Kubernetes API audit log (the "Kubernetes API audit" dashboard in
  Grafana, or the queries under [Search logs](#5-search-logs))

It's also worth searching the [incident log](./incidents/README.md) for the alert or symptom, in case it's happened
before.

### 3. Look at the current state

```shell
kubectl get nodes -o wide
kubectl get pods -A -o wide | grep -v -E 'Running|Completed'
kubectl get events -A --sort-by=.lastTimestamp | tail -50
kubectl -n <namespace> describe pod <pod>
kubectl -n <namespace> logs <pod> [-c <container>] [--previous]
kubectl top nodes
kubectl top pods -A --sort-by=memory
helm list -A --failed --pending
```

Use `-o wide` so you can see which node things are on; problems that only affect one node usually point at that
node or the network between them.

### 4. Query metrics

Use Grafana's dashboards for an overview, or query Prometheus directly:

```shell
curl -s http://localhost:9090/api/v1/query --data-urlencode 'query=up == 0' | jq '.data.result[].metric'
```

Some useful starting queries:

| Question                                  | PromQL                                                                 |
|-------------------------------------------|------------------------------------------------------------------------|
| Which scrape targets are down?            | `up == 0`                                                              |
| Which HTTP probes are failing?            | `probe_success == 0`                                                   |
| Pods restarting a lot                     | `increase(kube_pod_container_status_restarts_total[1h]) > 3`           |
| Containers being OOM killed               | `kube_pod_container_status_last_terminated_reason{reason="OOMKilled"}` |
| Node memory available                     | `node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes`          |
| Node disk space                           | `node_filesystem_avail_bytes{fstype!~"tmpfs\|overlay"} / node_filesystem_size_bytes` |
| WireGuard last handshake age (seconds)    | `time() - wireguard_latest_handshake_seconds`                          |
| k3s datastore backup age (seconds)        | `time() - k3s_datastore_backup_last_success_timestamp_seconds`         |
| Does a node need a reboot?                | `node_reboot_required`                                                 |
| Longhorn volume health                    | `longhorn_volume_robustness`                                           |
| Helm release states                       | `helm_chart_info` (negative is failed, 0 unknown, above 4 pending)     |

### 5. Search logs

Logs are collected by Alloy and stored in Loki. Use Grafana Explore with the Loki data source, or `logcli` with the
port-forward above (`logcli --addr=http://localhost:3100 query '<LogQL>'`). The labels available are:

| Source               | Labels                                                                           |
|----------------------|----------------------------------------------------------------------------------|
| Pod logs             | `namespace`, `pod`, `container`, `app`, `instance`, `component`, `node_name`, `job` (`<namespace>/<app>`) |
| Host systemd journal | `service="systemd-journal"`, `unit`, `node_name`                                  |
| Kubernetes events    | `job="loki.source.kubernetes_events"`, `namespace` (filter on `reason=` and `type=` in the line) |
| Kubernetes API audit log | `job="kubernetes-audit"`, `node_name` (JSON: use `| json`, then `user_username`, `verb`, `objectRef_resource`, `objectRef_namespace`, `objectRef_name`, `responseStatus_code`) |

Example queries:

```logql
# errors from a namespace
{namespace="keycloak"} |~ "(?i)error|exception"

# k3s itself on the controller
{service="systemd-journal", node_name="strix.xdc.omelette.gay"} | json | _SYSTEMD_UNIT =~ "k3s.*"

# warning events across the cluster
{job="loki.source.kubernetes_events"} |= "type=Warning"

# who changed things in a namespace in the last day, and what
{job="kubernetes-audit"} | json | verb=~"create|update|patch|delete" | objectRef_namespace="keycloak"
  | line_format "{{.user_username}} {{.verb}} {{.objectRef_resource}} {{.objectRef_name}} -> {{.responseStatus_code}}"

# everything one user or service account did
{job="kubernetes-audit"} | json | user_username="system:serviceaccount:cert-manager:cert-manager"

# denied requests
{job="kubernetes-audit"} | json | responseStatus_code=~"401|403"
```

The audit log records who made each request, what to and the response code, but never the request body, and Secrets'
and ConfigMaps' contents stay out of Loki. It leaves out reads by service accounts, nodes and control-plane
components, events and leases, so a missing read doesn't mean it didn't happen; changes are always there. Policy:
[`roles/omelette.k3s-audit-log/files/audit-policy.yaml`](../roles/omelette.k3s-audit-log/files/audit-policy.yaml). The
log is also on strix, in `/var/log/kubernetes/audit/` (the last few hundred MB), if Loki is down.

Kubernetes only keeps events for about an hour, so Loki is the place to look for events from earlier incidents.
Note that journal logs are only picked up when they are less than 12 hours old, so if Alloy has been down for longer
than that, check the host directly.

### 6. Look at the hosts

SSH in when the problem looks like it is below Kubernetes (node `NotReady`, k3s crashing, networking, disks), or when
kubectl isn't available. strix runs Rocky Linux 9 and grimhilde runs Rocky Linux 10, so package versions and the
output of host tools can differ between the two.

```shell
cat /etc/rocky-release
uptime
df -h                                   # Longhorn data lives under /var/lib/longhorn, k3s under /var/lib/rancher/k3s
free -h
systemctl list-units 'k3s*'             # find the k3s service, then:
journalctl -u <k3s service> --since "1 hour ago"
sudo k3s kubectl get nodes              # on strix only - works even when Vault/SSO is down and the API isn't reachable remotely
sudo k3s crictl ps -a                   # containers on this node, even if the API server is down
sudo k3s crictl logs <container-id>
sudo wg show                            # strix only - WireGuard peer and last handshake
cat /run/node-exporter/*.prom           # our textfile metrics (reboot required, WireGuard, k3s datastore backups)
needs-restarting -r                     # whether the node needs a reboot
sudo pending-security-fixes             # the security advisories waiting for that reboot
dnf history | head                      # recent automatic updates
systemctl list-timers k3s-datastore-backup.timer  # strix only - when the k3s datastore was last/next backed up
journalctl -u k3s-datastore-backup      # strix only - output of the k3s datastore backups
journalctl -u k3s-datastore-backup-verify  # strix only - output of the daily check of the newest one
```

From strix, you can check the tunnel to the home network with `ping 192.168.178.36` (grimhilde) and
`ping 192.168.178.1`.

## Specific alerts and problems

### `VaultIsSealed`

Vault has restarted (e.g. the pod was rescheduled, the node rebooted, or a Terraform change to its config) and needs
unsealing with the offline keys. While it's sealed, External Secrets can't sync, Terraform can't run,
and `./login.sh` won't work. The `vault-sealed` chain holds back `ExternalSecretSyncError` everywhere, and Vault's own
probe and not-ready alerts, until it's unsealed. Any still firing then are sent: External Secrets only retries on its
own schedule, so some may arrive after Vault is unsealed and clear by themselves.

**This needs a human.** For reference, the procedure is: if Vault's config was changed, restart it first with
`kubectl -n vault delete pod vault-0` (otherwise it'll break itself in the middle of a run), then unseal with
`kubectl -n vault exec -it vault-0 -- vault operator unseal` (or SSH to the host and run it as root there if you
can't get k8s credentials). The UI won't be available until it is unsealed.

While Vault is sealed, `./login.sh` won't work, so get credentials with `./bootstrap-auth.sh --coven` to
investigate. To check the state without changing anything: `kubectl -n vault exec vault-0 -- vault status`.

### `LocationUnreachable`, `WireguardPeerDown`, `LonghornNodeDown`, grimhilde `NotReady`

These are grouped as the `site-unreachable` chain. `LocationUnreachable` arrives first, on its own, after a minute or
two. About five minutes later an update lists the whole chain, titled like "🔴 3× site-unreachable:
LocationUnreachable", with the causes (`LocationUnreachable` and `WireguardPeerDown`) first and `LonghornNodeDown`
after them. They usually mean strix can't reach the home network: the home internet connection, janus (the router), grimhilde
itself, or the tunnel.

Which causes are firing tells you where to look:

- **Tunnel down and site unreachable**: the link (home internet, janus or the tunnel) is the likely problem.
- **Site unreachable with the tunnel up**: grimhilde itself, or just its node-exporter.

`LocationUnreachable` fires when node-exporter on a node can't be scraped for 1 minute, which is before its knock-ons
(`WireguardPeerDown` takes 5 to 7 minutes). It also fires when node-exporter alone is down on a node, and when a node
reboots for longer than a minute, though a planned reboot holds it back (see [`NodeCordoned`](#nodecordoned)).

While a cause is firing, the node and Kubelet alerts for that location (`KubeNodeNotReady`, `KubeNodeUnreachable`,
`KubeNodeReadinessFlapping`, `KubeletInstanceUnreachable`) are [inhibited](#inhibited-alerts), as are the alerts that
fire whenever either node is lost: `TargetDown`, `KubeDaemonSetRolloutStuck`, `LonghornVolumeNotAttached`, the CNPG HA,
lag and placement alerts, and `ThisIsFineDown` and Alertmanager failing to send to it (this-is-fine runs on grimhilde).
These are held back for the whole cluster, not just grimhilde, until the site is back. HTTP probe failures and pod
alerts for anything on grimhilde are not inhibited or grouped, so they still arrive separately.

Check:

- `sudo wg show` on strix - when was the last handshake?
- `systemctl status wg-quick@wg0` on strix
- Whether the `janus.gs.omelette.gay` DNS record still points at the home IP (it's in `machine_records` in
  [coven/platform/dns.tf](../coven/platform/dns.tf))
- Whether grimhilde is up and reachable from the home network (ping or SSH to 192.168.178.36). If it can be reached
  from home but not from strix, the problem is the tunnel or janus, not grimhilde.

If this happens during a deploy, the `hosts` job at the end of the "Deploy cluster configuration" GitHub Actions
workflow will also fail, because it needs its own WireGuard tunnel to janus to reach grimhilde.

Expect HTTP probes for anything running on grimhilde to fail at the same time, and Home Assistant's database to fail
over to its standby on strix. Volumes on strix aren't affected: each volume's only replica is on the node it runs on.

### "🔥 No Watchdog heartbeat from coven" in Discord

[this-is-fine](../tfmodules/this-is-fine/) on grimhilde hasn't had Alertmanager's `Watchdog` alert for 5 minutes, so
**other alerts may not be getting through**. It posts directly to Discord, not through Alertmanager, and says
"✅ … have resumed" when they come back. Work along the chain:

- **strix**: is it up, and can you reach it? If not, that's the outage, and nothing on the cluster can be changed
  until it's back. grimhilde keeps running what's already on it.
- **The WireGuard link**: from home, check strix and the tunnel as for `WireguardPeerDown` above. Alertmanager on
  strix reaches this-is-fine over it.
- **Prometheus and Alertmanager**: `kubectl get pods -n monitoring`. `Watchdog` should be firing in Prometheus
  (`ALERTS{alertname="Watchdog"}`), and in Alertmanager (port-forward above) without a silence. A silence on `Watchdog`
  stops the heartbeats too, so expire any.
- **The route**: Alertmanager's logs (`kubectl logs -n monitoring alertmanager-kube-prometheus-kube-prome-alertmanager-0`)
  say if it can't send to the `this-is-fine` receiver. A `401` means the token Alertmanager sends doesn't match
  this-is-fine's: both read the `this-is-fine-webhook-token` Secret, so restart this-is-fine if the Secret changed.

`this_is_fine_seconds_since_last_heartbeat` and `this_is_fine_heartbeats_total` show what it's had, when the link is
up. To check it can post to Discord, ask a human to approve running
`kubectl exec -n monitoring deploy/this-is-fine -- this-is-fine test-notify`.

### `ThisIsFineDown`

Prometheus can't scrape this-is-fine, so nothing would notice if alerting stopped. If `WireguardPeerDown` is firing
too, that's the cause. Otherwise check the pod with `kubectl get pods -n monitoring -l app.kubernetes.io/name=this-is-fine`
and its logs, which say if its configuration is wrong. If the `this-is-fine-webhook-token` or
`discord-alerting-webhook` Secret is missing, the pod is stuck in `CreateContainerConfigError` (see
`ExternalSecretSyncError`). It only runs on grimhilde, so it stays `Pending` while grimhilde is down.

### `ThisIsFineNotificationFailed`

this-is-fine couldn't post to Discord, so a "missing" or "resumed" message may not have arrived. It retries every
check. Its logs (`kubectl logs -n monitoring deploy/this-is-fine`) say why, without the webhook URL: usually the home
internet connection, or the Discord webhook having been deleted, in which case update the URL in Vault at
`gitops/grafana-discord-notifier`, which Alertmanager and Grafana use too.

### `LonghornVolumeStatusCritical`

A faulted volume has lost its replica: each volume has one
([ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)), so there's nothing to rebuild
from. Check whether its node is down first (see above). Then:

```shell
kubectl -n longhorn-system get volumes.longhorn.io
kubectl -n longhorn-system get replicas.longhorn.io -o wide
kubectl -n longhorn-system get nodes.longhorn.io
```

If the node came back, Longhorn usually salvages the replica by itself and the volume recovers. If it doesn't, or
the replica's disk is gone, restore the volume from its Longhorn backup (see
[backups and recovery](./backups-and-recovery.md)), which needs a human. A CNPG instance's volume doesn't need
restoring: [rebuild the instance](./backups-and-recovery.md#rebuilding-an-instance) from the primary.

### `LonghornVolumeExtraReplicas`

A volume is set to more than one replica, where every volume should have one
([ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)). Either it was made before the
change, or someone added a replica by hand. Set it to one replica with best-effort data locality, and Longhorn keeps
the replica on the node the volume is attached to and deletes the other:

```shell
kubectl -n longhorn-system patch volumes.longhorn.io <volume> --type=merge \
  -p '{"spec":{"numberOfReplicas":1,"dataLocality":"best-effort"}}'
```

Check the volume is attached on the right node first. For a CNPG instance,
[rebuild it](./backups-and-recovery.md#rebuilding-an-instance) instead, which also gives its volume zone node affinity.

### `LonghornVolumeNotAttached`

A pod has been waiting more than 10 minutes for a Longhorn volume that isn't attached. Volumes have one replica
([ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)), so a volume can only attach on
the node its replica is on: if that node is down or cordoned, the pod waits until it's back. It's held back while a
node is cordoned or unreachable (see the alert chains). Otherwise, find out why it isn't attaching:

```shell
kubectl -n <namespace> describe pod <pod>      # FailedAttachVolume or FailedScheduling events
kubectl -n longhorn-system get volumes.longhorn.io <volume> -o yaml   # status.conditions
kubectl -n longhorn-system get replicas.longhorn.io -l longhornvolume=<volume> -o wide
```

A pod that can't be scheduled (for example, its PV's node affinity points at a zone it isn't allowed in) also shows
here, as its volume never attaches.

### `PersistentVolumeReleased`

A PV has had no claim for more than a day, but wasn't deleted because its reclaim policy is `Retain`. It's usually the
old volume from [moving a volume to another zone](./backups-and-recovery.md#moving-a-volume-to-another-zone) or
[rebuilding a CNPG instance](./backups-and-recovery.md#rebuilding-an-instance), kept until the new one was checked.
The alert says which claim it belonged to. Once you're sure the data is in its new place, delete the PV and its
Longhorn volume:

```shell
kubectl delete pv <persistentvolume>
kubectl -n longhorn-system delete volumes.longhorn.io <persistentvolume>
```

If it was backed up, delete its backups too, from Longhorn's backup page: nothing else removes them (#313).

### `LonghornNodeStorageWarning` / `LonghornDiskStorageWarning`

Disk usage is over 70%. Longhorn is configured to allow over-provisioning, so volumes may have been created that
together exceed the available space. Find which volumes are using the space in the Longhorn UI, and check host disk
usage with `df -h`. Loki (`loki_storage_size`) and Prometheus (30Gi) are common large consumers.

### `KubeContainerOOMKilled`, `ContainerMemoryAboveRequest`, or `KubePodNotReady` for a `Pending` pod

Both usually mean a node is short of memory, or a container's requests no longer match what it uses. See
[resource requests](./resource-requests.md).

- **OOM-killed**: if the container has a memory limit, it hit it. Otherwise its node ran out of memory and the kernel
  killed whatever was furthest over its request. Compare the container's p95 usage with its request, and check
  `NodeMemoryHighUtilization` for the node.
- **Above its request**: not urgent. Resize the request from Prometheus as described there, check the node still has
  room, and change it in the module or app repo that sets it.
- **`Pending`**: `kubectl describe pod` shows why under Events (`Insufficient memory`, or no node matching its
  affinity). While strix is rebooting some pods are expected to wait for it. Otherwise, check what each node has left
  and whether a request has grown too big.

### Backup alerts (`LonghornNoRecentBackups`, `CNPGNoRecentBackups`, `MariaDBBackupFailed`, `MariaDBBackupStale`, `LastFailedArchiveTime`)

All backups go to the `coven-backups` GCS bucket. Common causes:

- The backup credentials secret is missing or out of date in the namespace - check the relevant `ExternalSecret`
  (keys are rotated every 30 days)
- Vault is sealed, so the secrets couldn't sync
- The GCP project has a problem (e.g. billing)

```shell
kubectl -n longhorn-system get backups.longhorn.io --sort-by=.status.backupCreatedAt | tail
kubectl get backups.postgresql.cnpg.io -A
kubectl cnpg status <cluster> -n <namespace>
kubectl get physicalbackups -A
```

`LonghornNoRecentBackups` covers volumes whose claim has the `recurring-job.longhorn.io/nightly-backup` label, and
`CNPGNoRecentBackups` covers databases that use the Barman Cloud plugin. Anything we don't back up on purpose never fires
them, and new volumes and databases have a day or so to get their first backup. Two changes need a backup taking by hand,
or they'll fire until the next scheduled one:

- Adding the label to a volume that's more than a day old. Take the backup in the Longhorn UI.
- A major Postgres upgrade, which starts a new archive (see
  [major upgrades](./backups-and-recovery.md#major-upgrades)).

`MariaDBBackupFailed` doesn't clear when a later backup succeeds: the operator reports the PhysicalBackup as failed for as
long as it keeps a failed Job, which is until there are more than 5. Once a backup has succeeded again, delete the
failed Jobs (`kubectl get jobs -n <namespace>`) to clear the alert.

For the k3s datastore, see [`K3sDatastoreBackupStale`](#k3sdatastorebackupstale--k3sdatastorebackupmissing).

### `PostgresRestoreTestOverdue`

Every week, a CronJob in the `postgres-restore-test` namespace restores each PostgreSQL database's newest backup and
checks it (see the [postgres-restore-test](../tfmodules/postgres-restore-test/README.md) module). This fires when one
hasn't succeeded in 8 days. The live database isn't affected, but we may not be able to restore it, so don't leave it.

`KubeJobFailed` normally comes first, 15 minutes after a test's last attempt fails, with the test's name in `job_name`. It
clears a day later without anything being fixed, so don't wait for this one: treat both the same way.

A failed Job, its logs and the database it restored are deleted after a day, but Loki keeps the logs
(`{namespace="postgres-restore-test"}`). Start with the test's own, which say which step failed:

```shell
kubectl get cronjobs,jobs,pods,clusters.postgresql.cnpg.io -n postgres-restore-test
kubectl logs -n postgres-restore-test job/<job> --all-containers --ignore-errors --prefix
```

- **"It didn't reach the live database's newest archived WAL segment":** part of the archive is missing, or the test is
  restoring an old one. For a self-deploying app that has had a major upgrade, check that the test's `postgresql_major`
  and `backup_server_name` were changed here too.
- **"The restore keeps failing" or "Gave up waiting":** look at the logs of the restored cluster's pods. Common causes
  are the read-only credentials (`kubectl get externalsecret -n postgres-restore-test`), a volume smaller than the live
  database's, or the WireGuard tunnel dropping.
- **"Prometheus doesn't know what WAL the live database has archived":** the live database isn't being scraped, or was
  renamed.

Once it's fixed, [run the test by hand](../tfmodules/postgres-restore-test/README.md#running-one-by-hand). A success
clears the alert.

### `MariaDBRestoreTestOverdue`

Every week, a CronJob in the `mariadb-restore-test` namespace restores each MariaDB database's newest backup and checks it
(see the [mariadb-restore-test](../tfmodules/mariadb-restore-test/README.md) module). This fires when one hasn't succeeded
in 8 days. The live database isn't affected, but we may not be able to restore it, so don't leave it.

As with [PostgreSQL's](#postgresrestoretestoverdue), `KubeJobFailed` normally comes first, and clears a day later without
anything being fixed. The Job and its logs are deleted by then, but Loki keeps the logs
(`{namespace="mariadb-restore-test"}`). Start with the test's own, which say which step failed:

```shell
kubectl get cronjobs,jobs,pods,mariadbs -n mariadb-restore-test
kubectl logs -n mariadb-restore-test job/<job> --all-containers --ignore-errors --prefix
```

- **"The restore failed":** the operator's own Job couldn't download or unpack the backup. Its pods are deleted straight
  away, so look for `restore-test-<name>-0-pb-init` in Loki. Common causes are the read-only credentials
  (`kubectl get externalsecret -n mariadb-restore-test`) and the WireGuard tunnel dropping.
- **"Gave up waiting for the restored database to be ready":** if the last status was "Not ready", the backup was unpacked but MariaDB didn't start on it.
  Look at `restore-test-<name>-0`'s logs in Loki.
- **"hours old":** the backups have stopped, so `MariaDBBackupStale` or `MariaDBBackupFailed` should be firing too, or
  they're going to a different folder from the test's `backup_prefix`.
- **"has no tables", or a list of tables with errors:** the backup itself is bad. Check the live database, then try an
  older backup (see [running one by hand](../tfmodules/mariadb-restore-test/README.md#running-one-by-hand)).

Once it's fixed, run the test by hand. A success clears the alert.

### `VolumeRestoreTestOverdue`

Every month, a CronJob in the `volume-restore-test` namespace restores each backed-up volume's newest Longhorn backup and
checks it (see the [volume-restore-test](../tfmodules/volume-restore-test/README.md) module). This fires when a volume
labelled for backup hasn't had a successful test in 35 days. The live volume isn't affected, but we may not be able to
restore it, so don't leave it.

First, check that there is a test. Its CronJob has the same name as the volume's claim:

```shell
kubectl get cronjobs,jobs,pods -n volume-restore-test
```

If there isn't, add one next to where the volume is defined. If there is, `KubeJobFailed` normally came first, and cleared
a day later without anything being fixed. The Job and its logs are deleted by then, but Loki keeps the logs
(`{namespace="volume-restore-test"}`), and they say which step failed:

- **"Longhorn couldn't restore the volume":** the lines before it have Longhorn's reason. If they only say that every
  replica failed, look in the `longhorn-manager` and `instance-manager` logs, and try an older backup (see
  [running one by hand](../tfmodules/volume-restore-test/README.md#running-one-by-hand)).
- **"has no finished backup":** `LonghornNoRecentBackups` should be firing too.
- **"Gave up waiting for Longhorn to restore the volume":** often the WireGuard tunnel or grimhilde's internet connection.
- **"It's empty":** the backup has no files on it, so check the live volume. If it's meant to be empty, set `may_be_empty`
  on the test.

Once it's fixed, run the test by hand. A success clears the alert.

### `K3sDatastoreBackupStale` / `K3sDatastoreBackupMissing`

The k3s datastore is snapshotted to GCS by the `k3s-datastore-backup` systemd timer on strix (see
[backups and recovery](./backups-and-recovery.md#k3s-control-plane--sqlite-state)). `K3sDatastoreBackupStale` fires
when the last successful backup is more than twice the backup interval old (12 hours by default).
`K3sDatastoreBackupMissing` fires when there's no record of a backup ever succeeding. The success time is kept on disk
and restored after a reboot, so a reboot alone won't trigger it. It normally means the very first backup on a host
failed, or node-exporter isn't being scraped on strix (in which case other alerts will be firing too).

These alerts aren't urgent in themselves, as nothing is broken until the datastore is lost, but don't leave them: old
snapshots are deleted after 14 days whether or not there are newer ones.

On strix:

```shell
systemctl list-timers k3s-datastore-backup.timer      # is the timer scheduled?
systemctl status k3s-datastore-backup                  # did the last run fail?
journalctl -u k3s-datastore-backup --since "1 day ago" # why?
cat /run/node-exporter/k3s-datastore-backup.prom
```

Common causes:

- **Authentication errors from rclone.** Terraform rotates the backup service account key every 30 days and deletes the
  old one, but strix only gets the new key when Ansible runs, at the end of the same deploy. If that `hosts` job
  failed, re-run it, or run the "Deploy cluster configuration" GitHub Actions workflow again.
- **"not enough free space".** The backup won't run unless there's at least twice the size of the datastore free in
  `/var/tmp`, so that it can never fill the disk the datastore is on. Check `df -h /var`.
- **Integrity check failures.** The snapshot is checked with `PRAGMA integrity_check` before it's uploaded. A failure
  here could mean the live datastore is corrupt, which is serious: tell a human straight away, and don't restart k3s.
- **The GCP project has a problem** (e.g. billing), as with the other backups.

Running `sudo systemctl start k3s-datastore-backup` takes a backup straight away (it's safe to run at any time, but
confirm with a human first as with any change). To check that the newest backup could be restored, without touching
the live datastore, run `sudo k3s-datastore-backup-verify`.

### `K3sDatastoreBackupVerifyOverdue`

Every day, the `k3s-datastore-backup-verify` systemd timer on strix downloads the newest datastore snapshot and checks it
could be restored (see [backups and recovery](./backups-and-recovery.md#checking-a-backup-can-be-restored)). This fires
when it hasn't passed for 3 days, or a day after it was set up if it never has. The cluster isn't affected, but we may
not be able to rebuild strix from the backup.

On strix, `journalctl -u k3s-datastore-backup-verify` has the output, with a `FAIL` line for each check that failed:

- **The snapshot is too old, or there are none:** backups have stopped. See
  [`K3sDatastoreBackupStale`](#k3sdatastorebackupstale--k3sdatastorebackupmissing), which also covers authentication
  errors and "not enough free space".
- **No bootstrap data:** k3s's CAs and encryption keys aren't in the snapshot under the current server token, so its
  secrets couldn't be decrypted. Check whether the token has changed.
- **Secrets that aren't encrypted:** they were last written before encryption was turned on, or it's been turned off. The
  output names them. Rewriting a secret encrypts it.

Once it's fixed, `sudo systemctl start k3s-datastore-backup-verify` runs it again (confirm with a human first), and
passing clears the alert.

### Leader-election controllers restarting on both nodes, `Slow SQL` in the k3s logs

If controllers that use leader election (the CNPG operator, plugin-barman-cloud, the Longhorn CSI sidecars, etc.) keep
restarting on both nodes with errors about failing to renew their lease, and `KubePodCrashLooping` flaps for them, the
k3s datastore is probably too slow to write to. Check the k3s logs on strix for `Slow SQL` warnings:

```logql
{service="systemd-journal", node_name="strix.xdc.omelette.gay"} |= "Slow SQL"
```

Leases have to be renewed within a few seconds, so even short write stalls cause this. Check whether the disk is slow
(the node-exporter disk dashboards in Grafana) or whether something else is holding the SQLite database open or locked. Check the size of
`/var/lib/rancher/k3s/server/db/state.db-wal` too: it should normally stay small. This happened in October 2026
because of Litestream; see the
[incident write-up](./incidents/2026-10-23-litestream-stalled-k3s-datastore-writes.md).

### `ExternalSecretSyncError`

```shell
kubectl get externalsecret -A
kubectl -n <namespace> describe externalsecret <name>
kubectl get secretstore -A
kubectl -n external-secrets logs deploy/external-secrets
```

Usually Vault is sealed (in which case `VaultIsSealed` holds these back), the Vault role/policy for that namespace is
missing, or the secret doesn't exist in Vault.
The roles are created by the `vault-k8s-secret` Terraform module.

### `PodSecurityAdmissionDenied` / `AdmissionPolicyDenied`

A pod was refused because its namespace's [Pod Security](./cluster-overview.md#pod-security) level doesn't allow
something it asks for. The metrics don't say which namespace, so find the workload from its events:

```shell
kubectl get events -A --field-selector reason=FailedCreate
kubectl -n <namespace> describe replicaset <name>      # or the Job, StatefulSet or DaemonSet
kubectl get ns <namespace> --show-labels
```

The event names the check that failed (e.g. `hostPath volumes`, or the policy's message). Either the workload changed
and asks for more than it needs, which is fixed in the chart values or the app's repo, or it needs an exception, which
is a reviewed change to the namespace's level in this repo, with a comment saying why. A refused
`kubectl --dry-run=server` also fires these, and they clear 10 minutes after the last refusal.

### `CertManagerCertNotReady` / `CertManagerCertRenewalOverdue` / `TraefikTLSCertificatesExpiring`

```shell
kubectl get certificates -A
kubectl get certificaterequests,orders,challenges -A
kubectl -n <namespace> describe certificate <name>
kubectl -n cert-manager logs deploy/cert-manager
```

We use the HTTP-01 challenge via Let's Encrypt, so the hostname must resolve to strix and be reachable through
Traefik. A stuck challenge often means DNS is wrong (check external-dns) or the Ingress isn't being served (check the
Traefik dashboard). Watch for `CertManagerHittingRateLimits` - repeatedly retrying can lock us out for a week.

### `ExternalDnsErrors`

```shell
kubectl -n external-dns logs deploy/hetzner-external-dns --all-containers
```

Usually a Hetzner API problem or a bad/expired API token (`gitops/hetzner` in Vault).

### `HttpProbeFailed`

A blackbox exporter `Probe` failed for the URL in the `instance` label. Work along the request path:

1. Does DNS resolve to strix?
2. Is the certificate valid?
3. Does Traefik have a router for the host (Traefik dashboard)? Are there errors there?
4. Is the backing Service's endpoints list empty (`kubectl -n <ns> get endpoints`)? Are the pods ready?
5. What do the app's logs say? If the pods are on grimhilde, is the tunnel up?

While `TraefikDown` fires, probe failures are [inhibited](#inhibited-alerts): every probe goes through Traefik.

### `TraefikDown`

Prometheus can't scrape Traefik, or there's no Traefik pod at all. Every site and probe goes through the one Traefik
on strix, so everything public is unreachable, and the `ingress-down` chain holds back `HttpProbeFailed` until it's
back. Probe failures still firing then are sent, so a site that stays down afterwards still shows up.

```shell
kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik -o wide
kubectl describe pod -n kube-system -l app.kubernetes.io/name=traefik
kubectl logs -n kube-system -l app.kubernetes.io/name=traefik --tail=100
```

k3s deploys Traefik from its bundled Helm chart, with our settings in a `HelmChartConfig`. A failed install shows in the
`helm-install-traefik` job's logs in `kube-system`. If the pod is running but Prometheus can't scrape it, check the
`traefik` ServiceMonitor's target in Prometheus (Status → Targets).

### CoreDNS alerts

CoreDNS runs one replica per location, and each location's lookups go to its own replica (see
[ADR 015](./adr/015-run-coredns-from-its-helm-chart-installed-by-k3s.md)). Names outside the cluster are forwarded to
the upstream servers in the host's `/etc/resolv.conf`: on grimhilde, the home router.

```shell
kubectl get pods -n kube-system -l k8s-app=kube-dns -o wide
kubectl get endpointslices -n kube-system -l kubernetes.io/service-name=kube-dns -o yaml   # each endpoint's zone hint
kubectl logs -n kube-system -l k8s-app=kube-dns --tail=100
kubectl get helmchart coredns -n kube-system   # FAILED; the helm-install-coredns job's logs say why
```

- **`CoreDNSMissingFromLocation`**: a location's lookups are going over the WireGuard link to the other location's
  replica, and will fail if the link drops. A replica stuck `Pending` usually means its location's node is cordoned or
  short of room. If both replicas are in one location, delete one: the spread constraint puts its replacement in the
  other.
- **`CoreDNSDown`**: nothing in the cluster can resolve names. Check the pods and the `helm-install-coredns` job. k3s
  installs CoreDNS from the `HelmChart` that `roles/omelette.coredns` puts in its manifests directory, so a broken one
  is fixed by running `configure-hosts.yml`.
- **`CoreDNSForwardHealthcheckFailureCount` / `CoreDNSForwardHealthcheckBrokenCount` / `CoreDNSForwardErrorsHigh` /
  `CoreDNSForwardLatencyHigh`**: an upstream server isn't answering, or answers with errors or slowly, so names outside
  the cluster fail to resolve in that location. Check the upstream servers in the host's `/etc/resolv.conf` (the
  alert's `to` label) answer from the host and, at home, the router and the internet connection. Health checks to IPv6 upstreams are left out, as pods have no IPv6 and they
  always fail.
- **`CoreDNSErrorsHigh` / `CoreDNSLatencyHigh`**: CoreDNS itself is answering badly. The logs show which names fail.

### `HelmDeployFailed` / `HelmDeployStuck` / `HelmDeployUnknown` / `HelmReleaseUpgradeLoop`

```shell
helm list -A --failed --pending
helm -n <namespace> history <release> --max 20
helm -n <namespace> status <release>
```

A release left in a `pending-*` state blocks future upgrades, so the next Terraform run will fail. Check the
GitHub Actions run that did the deploy for the error. Recovery is usually `helm rollback`, but confirm with a human
first, and check whether the release is owned by Terraform, an app repo or k3s.

Releases in `kube-system` (`traefik`, `traefik-crd`, `gateway-api-crd`) are installed by k3s's helm-controller from its
packaged manifests, and `coredns` from ours (`roles/omelette.coredns`). They're re-run from a `helm-install-<release>`
job whenever helm-controller thinks they need it. `HelmReleaseUpgradeLoop` means something is upgrading a release over
and over: look at the timestamps and descriptions in `helm history`, and for k3s's releases, the job's logs (`kubectl -n
kube-system logs job/helm-install-<release>`). A k3s upgrade that ships a broken chart or job image can cause this; see
the [2026-12-08 incident](./incidents/2026-12-08-helm-deploy-failed-alert-missed-gateway-api-crd-upgrade-loop.md).

### `NodeNeedsRestarting`

OS updates have been applied by `dnf-automatic` that need a reboot. The fix is a human running
`uv run ansible-playbook -i coven/inventory plays/rolling-reboot.yml`, which does each node in turn.

How soon depends on what the updates fix. On the node, `sudo pending-security-fixes` lists the security advisories
that are waiting for the reboot, most severe first, and `dnf updateinfo info <advisory>` lists the CVEs in one.
Judge them by relevance rather than the advisory's severity: a kernel advisory often bundles dozens of CVEs, most of
them for hardware or features we don't use (s390, wifi, Ceph, sound). The ones that matter here are:

- container escapes and privilege escalation (OverlayFS, namespaces, use-after-free in core code), since both nodes
  run other people's containers
- the network stack and firewall, especially on strix, which is on the internet

If nothing relevant turns up, or the updates are bug fixes only, the reboot can wait for a convenient time. A
relevant privilege escalation or container escape is worth doing within a day or two, and anything remotely
exploitable on strix straight away.

While each node is cordoned and rebooted, `NodeCordoned` holds back the alerts that a reboot is expected to set off
(see the next section), so a reboot sends one message rather than a dozen.

The playbook waits up to 15 minutes before each node for every database to be healthy with its primary in its preferred
zone, and up to 5 minutes after cordoning for the primaries to leave the node. If it gives up, its output lists the
databases it was waiting for (see [Postgres alerts](#postgres-alerts)). Run it again once they're fixed: it skips nodes
that no longer need a reboot. If it gave up after cordoning, the node is still cordoned: uncordon it first, as its
primaries can't move back to it until then.

### `NodeCordoned`

A node is cordoned, usually because `rolling-reboot.yml` is about to reboot it, and stays cordoned until the playbook
sees it Ready again after the reboot. While it fires, the `node-maintenance` chain
([values/chains/node-maintenance.yaml](../tfmodules/kube-prometheus-stack/values/chains/node-maintenance.yaml))
[inhibits](#inhibited-alerts):

- that node's own alerts, such as `KubeNodeNotReady` and `LocationUnreachable`
- alerts that repeat the cause without saying which node they're about: lost redundancy (`LonghornNodeDown`,
  `LonghornVolumeNotAttached`, CNPG, `CoreDNSMissingFromLocation`, `TargetDown`), DaemonSets, `ThisIsFineDown`, and
  Alertmanager failing to reach this-is-fine on grimhilde. These are held back for the whole cluster while any node is
  cordoned

Alerts that something is down for users, such as `HttpProbeFailed`, `KubePodNotReady` or `MySQLDown`, aren't
inhibited: public workloads shouldn't depend on one node. Nor is `VaultIsSealed`, as Vault has to be unsealed by hand
after it restarts. Anything still failing once the node is uncordoned is sent then, so a reboot that leaves something
broken still shows up.

This only covers grimhilde's reboots, and only from the cordon until the node is Ready:

- Rebooting strix takes Prometheus and Alertmanager down with it, so nothing is evaluated or sent until it's back
  (this-is-fine posts that the heartbeats stopped), and nothing is held back afterwards. `NodeCordoned` for strix may
  be sent before they stop, and then never resolve in Discord.
- Cordoning a node makes CNPG switch its primaries to the other node, and the switch-to-preferred-zone job only moves
  them back once it's uncordoned, so `CNPGPrimaryOutsidePreferredZone` can fire if a reboot takes long.

`NodeCordoned` is an info alert, and for a grimhilde reboot the one message about it. After 30 minutes it becomes a
warning: a reboot normally takes under 10 minutes, so either the node hasn't come back, the playbook failed, or the
node was left cordoned. Check:

- whether `rolling-reboot.yml` is still running, or failed (its output says at which step)
- `kubectl get nodes`: a node that's `Ready,SchedulingDisabled` with no reboot in progress needs
  `kubectl uncordon <node>` (proposed to a human, like any other change)
- for a node that hasn't come back, whether it's reachable at all (`LocationUnreachable` for grimhilde is held back
  while it's cordoned)

### Postgres alerts

```shell
kubectl get clusters.postgresql.cnpg.io -A
kubectl cnpg status <cluster> -n <namespace>
kubectl -n <namespace> logs <cluster>-<n>
```

Each cluster has an instance on each node (`podAntiAffinityType: required`), and its primary in its preferred zone
(the `coven.omelette.gay/preferred-zone` label). The `switch-to-preferred-zone` CronJob in `cnpg-system` moves a primary
back after a switchover or failover.

**`CNPGClusterOffline`** (or **`MySQLDown`** for a MariaDB) means the app's database has no instance running, so the
app is down too. The `database-down` chain holds back the app's `HttpProbeFailed` and the database's own
`CNPGInstanceMetricsAbsent` and `CNPGClusterHACritical`, matched by `part_of` (see
[labelling an app](./deploying-apps.md#labelling-an-app)). The app's pod alerts still arrive. Start with
`kubectl cnpg status` and the instances' events.

**`CNPGPrimaryOutsidePreferredZone`** means a database's primary isn't in the zone set by its cluster's
`coven.omelette.gay/preferred-zone` label (`xdc` for most, `gs` for Home Assistant's; see
[ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)), so its apps reach it over the
WireGuard tunnel. The `switch-to-preferred-zone` CronJob in `cnpg-system` normally switches a primary back within five
minutes of the instance in its preferred zone being ready, so this firing means it couldn't. Its logs say what it's
waiting for (`kubectl logs -n cnpg-system job/<latest switch-to-preferred-zone job>`): the cluster not being healthy,
or no ready instance in the preferred zone on a schedulable node. Once that's fixed it switches back by itself; to do
it by hand, which briefly interrupts the app's connections:

```shell
kubectl cnpg promote <cluster> <instance in the preferred zone> -n <namespace>
```

**`PostgresReplicationSlotInactive`** means a standby isn't streaming from the primary, which keeps WAL for it until it
catches up, so the primary's volume fills. Find the standby with `kubectl cnpg status`: it's usually down, or on the
other side of a broken WireGuard link, and `CNPGClusterHACritical` is firing too. If the standby is gone for good,
CNPG removes its slot when it removes the instance.

**A replica that won't start after an image change** (`CNPGClusterHACritical`, the cluster stuck in `Waiting for the
instances to become active`, the replica's startup probe failing) is usually the new image rejecting the old
`postgresql.conf`. Postgres's own messages are in the instance manager's `stderr` field:

```shell
kubectl -n <namespace> logs <cluster>-<n> -c postgres | grep -m1 'startup value of a parameter' | jq -r .stderr
```

`invalid value for parameter "lc_messages": "en_US.utf8"` means the database was created on the legacy
`postgresql:16` image and needs `lc_messages`, `lc_monetary`, `lc_numeric` and `lc_time` set to `C.UTF-8` in
`cluster.postgresql.parameters` before it can run on the catalog's minimal images. The primary keeps running the old
image until the replica is healthy, so the app stays up. See the
[2026-11-27 incident](./incidents/2026-11-27-keycloak-replica-failed-to-start-on-minimal-image-missing-locale.md).

**A new cluster that has never archived WAL** (`LastFailedArchiveTime` soon after it's created, its first backup stuck
in `started`, then `LongRunningTransaction` and `CNPGClusterLowDiskSpaceWarning`) is usually a GCS permission problem.
Before a new cluster archives its first WAL file, Barman Cloud checks the bucket, which needs `storage.buckets.get`.
Existing clusters passed that check long ago, so they keep working with the same key. Look for `403` in the plugin
sidecar's logs:

```shell
kubectl -n <namespace> logs <cluster>-<n> -c plugin-barman-cloud | grep -i 'error'
```

Until archiving works, WAL builds up on the primary's volume (about 2.3 GB a day even when idle, as CNPG switches WAL
file every 5 minutes), and Postgres stops when the volume is full. See the
[2026-11-22 incident](./incidents/2026-11-22-new-vikunja-database-could-not-archive-wal-to-gcs.md).

### `LokiDown`

Prometheus can't scrape Loki (`loki-0` in `monitoring`), so logs aren't being stored. Alloy keeps retrying until it's
back, but loses what it hasn't sent if it restarts in the meantime (see the [logging
module](../tfmodules/logging/README.md#when-loki-cant-be-reached)). `AlloyDroppingLogs` only fires for logs that Loki
refuses. These, Loki's RustFS drive timeouts, `LokiFlushFailing` and Loki's own request alerts are grouped as the
`logging-pipeline` chain, causes first. Nothing in it is inhibited, as each says something is broken.

```shell
kubectl get pods -n monitoring -l app.kubernetes.io/name=loki -o wide
kubectl describe pod -n monitoring loki-0
kubectl logs -n monitoring loki-0 --previous --tail=100
```

A Loki that starts but can't reach its store fails differently: see the next section.

### `K3sAdminCertificateUsed`

Someone or something used the cluster as `system:admin`, the k3s admin client certificate in
`/etc/rancher/k3s/k3s.yaml` on strix. It's cluster-admin that doesn't go through Vault or Keycloak.

**If you're on break-glass** (`./bootstrap-auth.sh`, or `./terraform.sh` after it), this is expected. Run
`./login.sh --coven` when you're done, which replaces the certificate in your kubeconfig. The alert clears 15 minutes
after the certificate was last used.

**If nobody is**, find out where it's being used from, and what it did:

```logql
{job="kubernetes-audit"} |= "system:admin"
  | json username="user.username", first_ip="sourceIPs[0]", second_ip="sourceIPs[1]", user_agent="userAgent", verb="verb", request_uri="requestURI"
  | username="system:admin"
  | line_format "{{.first_ip}} {{.second_ip}} {{.user_agent}} {{.verb}} {{.request_uri}}"
```

| Source addresses | Client | What it is |
|---|---|---|
| `127.0.0.1` only | `kubectl/v<version>+k3s1` | k3s's own `kubectl` on strix. Ansible's k3s role runs it whenever hosts are configured, `k3s-datastore-backup-verify` runs it daily, and it's what `sudo k3s kubectl` uses. The alert ignores these |
| A public address | `kubectl`, `Helm`, Terraform and so on | `bootstrap-auth.sh` on someone's own machine. Ask them whether it was them, and whether the address is theirs. Home addresses are usually IPv6, where only the first four groups stay the same |
| `127.0.0.1`, then a second address | Anything | Requests through a proxy, such as `kubectl proxy`. The second address is where they came from |
| Anything else, or an address nobody recognises | Anything | The certificate has been copied somewhere it shouldn't be. Tell a human straight away |

Our other logs can't confirm whose address it is: Vault's audit log and Keycloak's logins aren't in Loki, and Traefik's
access logs only have IPv4 addresses, as our sites aren't served over IPv6.

The addresses are a strong clue, not proof: they include any `X-Forwarded-For` header, which the client can set. This
repository is public, so don't write real addresses in an incident or an issue.

The alert can't fire while Loki is down, which may be just when break-glass is needed, and it misses requests whose logs
reach Loki more than 15 minutes late. The query above still finds those.

### RustFS and Loki storage alerts

`RustfsScannerFailuresDetected`, `RustfsScannerNotCompleting`, `RustfsDriveTimeouts`, `LokiFlushFailing`. Loki's drive timeouts and flush failures
are part of the `logging-pipeline` chain (see [`LokiDown`](#lokidown)), so they arrive together. Each app with object storage has its own
RustFS (`<app>-rustfs` in the app's namespace; Loki's is `loki-rustfs` in `monitoring`), with one Longhorn volume.
`service_name` in the alert says which.

```promql
sum by (service_name) (increase(rustfs_scanner_failed_cycles_total[1h]))
rustfs_scanner_bucket_failure_debt
sum by (service_name) (increase(rustfs_system_drive_timeout_errors_total[10m]))
increase(loki_ingester_chunks_flush_failures_total[1h])
increase(loki_s3_request_duration_seconds_count{operation="S3.PutObject",status_code="500"}[1h])
```

- **Scanner failures:** the reason is in the store's logs (`kubectl -n <namespace> logs deploy/<app>-rustfs`). See the
  [2026-12-16 incident](./incidents/2026-12-16-loki-rustfs-scanner-failing-with-read-only-file-system.md), where it was
  a read-only `/tmp`, not the volume.
- **Scanner not completing, with `object_metadata_missing` in the store's log:** an object has data on disk but no
  `xl.meta`, usually from a delete that didn't finish, and from RustFS 1.1.0 one of these stops the bucket's scan ever
  completing. The warning gives the path, but only about once a day, so search a few days of logs in Loki. Look at the
  object's folder with `ls -laR --full-time`. Before clearing it, find out why the delete didn't finish, as we don't know
  what caused one of the two we've had: check RustFS's and the app's logs for the minute the folder was last changed, and
  add what you find to [#330](https://github.com/omelette-gay/coven/issues/330). A second unexplained one is worth
  reporting upstream. Then, if the object is no longer wanted (e.g. a Loki chunk past its 84-day retention),
  propose copying the folder off the volume, then sending an S3 delete for that exact key, which lets RustFS check it's
  safe. That didn't clear either object in the
  [2026-12-20 incident](./incidents/2026-12-20-loki-rustfs-scans-blocked-by-two-half-deleted-chunks.md), and removing the
  folder by hand did, but RustFS advises against that, so keep it as a last resort.
- **`delete_recovery_status` warnings that never stop:** a delete left something behind that RustFS won't settle by itself.
  The same incident has the command to find it. An S3 delete for that key clears one with only an `xl.meta.bkp` left.
- **One failed scan after a restart**, with `scanner directory changed during traversal`: a RustFS 1.1.0 bug when the app
  writes during a scan. The next scan should complete.
- **Scanner not completing otherwise:** each cycle stops at the scanner's time limit
  (`rustfs_scanner_cycle_max_duration_seconds`, 30 minutes by default) before it has scanned the whole store, and the next starts again. Check
  `rustfs_scanner_last_cycle_partial_reason` and `sum by (reason) (increase(rustfs_scanner_partial_cycles_by_reason_total[1d]))`
  (`runtime` means the time limit), and how many objects a cycle gets through (`rustfs_scanner_last_cycle_objects_scanned`).
  Until a cycle completes, the store's usage data stays empty and `rustfs_scanner_bucket_failure_debt` doesn't clear.
  To see what's slowing it, compare `rate(rustfs_scanner_disk_io_budget_wait_seconds_sum[1h])` (time waiting on the
  per-disk I/O budget) and `rustfs_scanner_last_cycle_throttle_sleep_duration_seconds` with the volume's disk busy
  time. Longhorn's devices report themselves as rotational, so the `object-store` module sets the budget explicitly to
  RustFS's flash values; if the budget is still the main wait, check those environment variables are on the pod.
- **Drive timeouts, often with Loki's flush failures:** the volume is too slow to answer. Both happened after strix
  reboots on 2026-12-07 and 2026-12-11, and stopped by themselves after a few hours. A reboot empties the page cache,
  and RustFS 1.0.7 very likely then walked all of `loki-chunks` from disk, half of it over the tunnel to the replica
  grimhilde had at the time ([#270](https://github.com/omelette-gay/coven/issues/270)). RustFS 1.1.0 has fixes for this,
  and the volume's only replica is now on strix, so don't assume a reboot explains it. Check the volume's health in
  Longhorn (see [`LonghornVolumeStatusCritical`](#longhornvolumestatuscritical)) and the node's disk I/O in Grafana.

### Routing problems

Use the Traefik dashboard to find the router or middleware that's failing, and check Traefik's logs:

```shell
kubectl -n kube-system logs deploy/traefik
```

A typical cause is an Ingress referencing a middleware (e.g. `kube-system-redirect-https@kubernetescrd`) or secret
that doesn't exist. Traefik is configured through a `HelmChartConfig` in
[tfmodules/stack-bootstrap/traefik.tf](../tfmodules/stack-bootstrap/traefik.tf).

### Connections refused by a network policy

A connection that a NetworkPolicy doesn't allow fails straight away with "connection refused", as if nothing were
listening. Suspect a policy if one changed recently, or if the pod works from its own namespace but not from another. It
can show up long after the change, when a connection reopens or a pod moves to the other node.

k3s doesn't log what it refuses, but it counts it. While the connection is being retried, run this on the node of the
pod being connected to, and on the other pod's node if that has an egress policy:

```shell
sudo sh -c 'PATH=$PATH:/var/lib/rancher/k3s/data/current/bin/aux iptables -vnL' | grep log-drop | awk '$1 != "0"'
```

Each line names a pod that had packets refused, in either direction. The counts start again whenever a pod or policy
changes, and stop at about 10 packets a minute for each pod. Ignore rules labelled `DROP by policy`: they also count
packets that another policy goes on to allow.

The fix is an allow in code. If it can't wait, see
[removing a bad policy](./network-policies.md#removing-a-bad-policy).

### The Kubernetes API is unreachable

strix is the only controller, so:

1. Can you SSH to strix? If not, the host or its network is down - check the Hetzner Robot console (needs a human).
2. Is the k3s service running? Check its journal for errors.
3. Is the disk full (`df -h`)? SQLite and containerd both fail badly when out of space.
4. If `./login.sh` is what's failing, the API might be fine but Vault or Keycloak might not be. Try
   `./bootstrap-auth.sh --coven` and then `kubectl get nodes`, or run `sudo k3s kubectl get nodes` on strix.

If the datastore is lost, it can be restored from the snapshots in GCS - see
[backups and recovery](./backups-and-recovery.md#disaster-recovery-rebuilding-the-controller). This needs a human.

### CI can't log in, or a plan is waiting for approval

Only `main`'s copy of three reusable workflows, in the right environment, can log in (see
[CI and its credentials](./ci.md)). Refusals look like:

- **Vault** (the `login to Vault` or `log in to k8s` step): `error validating claims: claim "job_workflow_ref" does not
  match any associated bound claim values`, or the same for `environment` or `repository_id`, or
  `claim "environment" is missing`.
- **GCP** (the `login to GCP` step, or the first Google API call): `unauthorized_client` from the token exchange
  (`sts.googleapis.com`), or `403` / `Permission ... denied` when Terraform or Ansible first uses Google.

Work out which claim didn't match:

1. **Is the job running `main`'s copy of the reusable workflow?** The run's page shows which workflow file and ref each
   job used. A caller that uses `./.github/workflows/...`, `@` a branch or tag, or steps copied out of the reusable
   workflow is refused, as it should be. Put the caller back to `omelette-gay/coven/.github/workflows/<file>@main`.
2. **Does the job have the right environment?** A job with no environment, or the wrong one, is refused. Apply and the
   host playbook only work on `main`. GitHub blocks other branches before the job starts, with `Branch "..." is not
   allowed to deploy to coven due to environment protection rules`.
3. **Did a role name change?** The composite actions name the Vault roles (`coven-tfplan` and so on). If they don't
   match [tfmodules/stack-platform/vault.tf](../tfmodules/stack-platform/vault.tf) and
   [coven/platform/githubactions.tf](../coven/platform/githubactions.tf), Vault says the role doesn't exist.
4. **Did a reusable workflow get renamed, or the repository recreated?** The bindings name each file and coven's
   repository ID. Both are in the Vault roles and in `coven_ci_workflows` in
   [coven/bootstrap/githubactions.tf](../coven/bootstrap/githubactions.tf), and need changing in the same pull request.
   GCP's side is applied by a project owner, as CI can't change the pools, so apply bootstrap locally before merging.
5. **Has someone changed the environments or rulesets?** Check them as in
   [Checking the gate](./ci.md#checking-the-gate).

Don't loosen a binding to get a run through, for example by adding a branch's ref or allowing no environment. That's
the gate. Fix the workflow instead, and if a deploy is urgent, apply from your own machine as break-glass (see the
README).

**A plan waiting with `Waiting for review: coven-plan-review needs approval`** isn't a failure. Renovate's plans, and
any plan not opened and triggered by Chris or Meg, need one of them to approve it, after
[checking the change](./ci.md#approving-plans). A plan that **fails with a gitleaks error** found
something that looks like a secret in the plan, so the comment only lists the changed addresses. Run the plan locally
to see what it was.

### Vulnerability reports

Trivy Operator scans running images. These are informational rather than alerts, but are available with
`kubectl get vulnerabilityreports -A` and in the Trivy Grafana dashboards.

Trivy is configured with `ignoreUnfixed`, so reports only list vulnerabilities that have a fixed version available.
One with no fix yet won't appear until a fix is released. To clear a finding, update the image, usually through a
Renovate PR for its tag or chart. If an image is deployed as `latest`, pin a version instead so Renovate can manage it.
Reports are regenerated every 24 hours (the chart's default `scannerReportTTL`), so it can take up to a day for an
update to show.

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
show as suppressed. Or use the Alertmanager API through a [port-forward](#port-forwards):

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

**Never silence `Watchdog`**: that stops the heartbeats to [this-is-fine](./cluster-overview.md#alerting) too. As
with anything else that changes state, agents propose a silence rather than creating one.

## Reporting back

When you've finished investigating, report:

- Which alerts were firing, and which you think share a root cause
- What you checked, and the evidence (commands and their relevant output)
- The likely root cause, and how confident you are
- Whether it has resolved itself or is ongoing
- Suggested fixes, split into immediate mitigations (needing human approval) and durable changes (which file in
  this repo, or which app repo, should change)

If it was a real incident (see [when to write one](./incidents/README.md#when-to-write-one)), draft a write-up for the
[incident log](./incidents/README.md) from what you found, using the template there, and include it in the pull
request for the fix. If the fix involves a significant decision, draft an [ADR](./adr/README.md) for it too.

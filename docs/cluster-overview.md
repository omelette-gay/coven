# Cluster Overview

This document describes how our k3s cluster ("coven") is built and configured. It is written primarily so that an AI
agent diagnosing alerts or errors on the cluster has the context it needs, but should be just as useful to humans.
For the practical "how do I start investigating" guide, see [diagnosing issues](./diagnosing-issues.md).

## Key principles

- **Everything is infrastructure as code.** The source of truth for the cluster is this repo (and, for some apps, the
  app's own repo). Manual changes made with `kubectl edit`/`kubectl apply`/`helm upgrade` or by hand on the hosts will
  either be reverted on the next run of Ansible/Terraform, or cause drift that breaks the next run. A fix is only
  really a fix once it is in code.
- **Changes are deployed by GitHub Actions on merge to `main`.** The host playbook and `terraform apply` run
  automatically on every push to `main` (see [.github/workflows/](../.github/workflows/)). Terraform also runs a plan on
  every pull request. So "what changed recently?" can usually be answered with `git log` on this repo. Only `main`'s
  workflows get credentials, and some plans wait for approval: see [CI and its credentials](#ci-and-its-credentials).
- **Dependency versions are bumped automatically by Renovate.** Helm chart versions are pinned in the `helm_release`
  resources in the `.tf` files, and Terraform provider versions in the lock files. Renovate PRs are merged frequently, so
  a recent chart upgrade is a common cause of new alerts.
- **Secrets live in Vault, never in the repo.** See [secrets](./secrets.md).
- **New features go to the testlab first.** We prefer to develop new features on the Vagrant testlab before
  deploying them to coven. Bug fixes can go straight to coven. See [Testlab](#testlab).
- **Significant decisions are recorded as ADRs** in [adr/](./adr/README.md), which say why things are the way they are.
  Check there before reversing a deliberate choice, and add one for any new decision that's hard to undo.
- **Incidents are written up** in the [incident log](./incidents/README.md), one file per incident.

## Ansible vs Terraform

Ansible configures the hosts, and Terraform everything on the cluster (see
[ADR 002](./adr/002-three-stack-terraform-for-cluster-configuration.md)):

| Layer                                  | Tool          | Where                                                                  |
|----------------------------------------|---------------|------------------------------------------------------------------------|
| Host OS configuration                  | Ansible       | [plays/configure-hosts.yml](../plays/configure-hosts.yml)              |
| k3s installation                       | Ansible       | `xanmanning.k3s` role (external, see [requirements.yml](../requirements.yml)), at the version pinned in [plays/configure-hosts.yml](../plays/configure-hosts.yml) |
| Operators and base services (Longhorn, monitoring, cert-manager, CNPG, Vault, ESO, Keycloak) | Terraform | `coven/bootstrap/`, using [tfmodules/stack-bootstrap/](../tfmodules/stack-bootstrap/) |
| Vault and Keycloak configuration, and services apps depend on | Terraform | `coven/platform/`, using [tfmodules/stack-platform/](../tfmodules/stack-platform/) |
| Apps                                   | Terraform     | `coven/apps/`, using modules in [tfmodules/](../tfmodules/)            |
| GCP project, DNS zones, cloud resources | Terraform    | Mostly `coven/bootstrap/`; DNS records for apps in `coven/apps/`        |
| Self-deploying apps                    | The app's own repo, and Terraform | GitHub Actions in each app repo, deploying with Helm into its own namespace. Its namespace, Vault access, secrets and SSO client are in `coven/apps/` |

When working out how to fix something, first find out which of these owns it, as that tells you where the change
needs to be made.

### What Ansible manages

Everything runs against the nodes themselves, as root:

- `omelette.hostbase` - hostname, timezone (UTC) and the EPEL repository
- `omelette.auto-updates` - `dnf-automatic` applying OS updates automatically, plus a textfile exporter that reports
  when a reboot is needed (feeds the `NodeNeedsRestarting` alert)
- `omelette.ssh-users` - SSH users and keys (the `ssh_users` group var)
- `omelette.wireguard` - the WireGuard tunnel from strix to the home network (see [Networking](#networking)), plus a
  textfile exporter for handshake metrics
- `omelette.k3s-backup` - a systemd timer snapshotting the k3s datastore to GCS every 6 hours, and restoring it if it's
  missing (controller only)
- `omelette.k3s-node-shutdown` - has the kubelet stop pods in priority order when the node shuts down, Longhorn's
  after the pods using its volumes (see [ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md))
- `xanmanning.k3s` - installs and configures k3s, at the version pinned in `plays/configure-hosts.yml`
- `omelette.storage` - iSCSI tools needed by Longhorn

### What Terraform manages

Terraform state is stored in the `coven-tfstate` GCS bucket. The `coven/` folder is production; `testlab/` is the
local Vagrant VM. Each environment has three stacks, each with its own state, applied in order (see
[ADR 002](./adr/002-three-stack-terraform-for-cluster-configuration.md) for what goes where):

- `bootstrap/` - operators, CRDs and base services, and on coven the cloud resources everything else needs. It can't
  use Vault, so on coven it reads the Hetzner token from `HCLOUD_TOKEN`.
- `platform/` - configures Vault and Keycloak, and runs services that apps depend on.
- `apps/` - leaf services that nothing else in the cluster depends on.

The bootstrap and platform stacks are shared modules (`tfmodules/stack-bootstrap/` and `tfmodules/stack-platform/`),
so both environments run the same platform. Each service in them is its own module in `tfmodules/` (e.g.
`tfmodules/keycloak/`, `tfmodules/logging/`); see each stack's README. Apps differ between environments, so each environment's `apps/` defines
them directly.

Between them, they manage:

- Bootstrap: Longhorn (`longhorn-system`, the default storage class) and the namespace volume restore tests run in
  (`volume-restore-test`), the Prometheus Operator CRDs, kube-prometheus-stack with its alert rules and Grafana's
  Postgres cluster, the blackbox exporter and helm-exporter (`monitoring`), Traefik's metrics config, cert-manager and
  the Let's Encrypt issuer, the HTTPS redirect middleware, the CloudNativePG operator, barman-cloud plugin and
  PostgreSQL image catalog (`cnpg-system`), the namespace PostgreSQL restore tests run in (`postgres-restore-test`),
  Vault (`vault`), External Secrets Operator (`external-secrets`), and Keycloak and its Postgres cluster (`keycloak`)
- Platform: Vault's auth methods, policies, secrets engines and CA, and cert-manager's Vault issuer; the `omelette.gay`
  realm, its `admins` group and Terraform's own Keycloak user; Grafana's SSO client and Discord alerting; on coven,
  this-is-fine, the dead man's switch for alerting; Loki (with a
  RustFS object store) and Alloy; Longhorn's backup credentials, its nightly backup job
  and its weekly trim job;
  external-dns (`external-dns`), and on coven the machines' DNS records; Postfix for outbound mail (`mail`), with its DKIM key and DNS
  records; the MariaDB operator (`mariadb-system`) and the namespace MariaDB restore tests run in
  (`mariadb-restore-test`)

- GCP project resources: APIs, the `coven-tfstate` bucket (which keeps old versions of each stack's state for 30 days,
  as state holds secrets), the `coven-backups` bucket (with a 14-day expiry on objects under `k3s/` only), the roles
  that let services and CI use it (each service's own backup service account, limited to its folder, is made alongside
  the service, see [backups and recovery](./backups-and-recovery.md#who-can-reach-which-backups)), the
  `k3s-cluster-token` secret, the workload identity pools for GitHub Actions and for the
  cluster's service accounts (applied by a project owner, as CI can only read them), billing budget alerts
- Hetzner DNS zones and static records (Fastmail, Bluesky and GitHub verification, GitHub Pages CNAMEs)
- `glitchtip` namespace - GlitchTip error tracking (errors.omelette.gay)
- `vikunja` namespace - Vikunja task lists and kanban boards (tasks.omelette.gay), with its Postgres cluster, a
  RustFS object store for attachments, and agentgateway in front of its MCP server for OAuth (see ADR 008)
- `outline` namespace - Outline wiki (docs.omelette.gay), with its Postgres cluster, Valkey, and a RustFS object store
  for attachments, served to browsers at docs-files.omelette.gay
- `minecraft-<server_id>` namespaces - Minecraft servers
- `factorio-<server_id>` namespaces - Factorio servers
- A namespace per self-deploying app, with Vault access for its GitHub repo, and any secrets, Keycloak client or object
  store it needs
- `luna-multiplayer` namespace - Luna Multiplayer (Kerbal Space Program) servers, installed from the Helm chart published
  by [luna-multiplayer-helm-chart](https://github.com/omelette-gay/luna-multiplayer-helm-chart). Renovate bumps the
  chart version in `tfmodules/luna-multiplayer/main.tf`
- `trivy-system` namespace - Trivy Operator vulnerability scanning
- A namespace per retired domain (e.g. `cjn-me-uk`) - redirects to the domain that replaced it

### Self-deploying apps

Apps with a file in [coven/apps/](../coven/apps/) that uses the `app-namespace` and `github-deployment-role` modules
(e.g. `wedding`, `home-assistant`, `weight-tracker`, `pling-org-uk`, `chrisn-xyz`) deploy themselves from their own
GitHub repos, using Vault to obtain credentials scoped to their namespace. This repo only sets up the namespace's
access, secrets and SSO client. If an alert is for one of those namespaces, the workload itself is defined in the app's
repo, whose name is in that file as `github_repo`, not here. See [deploying apps](./deploying-apps.md).

### Things k3s provides itself

k3s ships with some components that are not deployed by us directly: Traefik (ingress, in `kube-system`),
metrics-server and ServiceLB (`svclb-*` pods). We customise Traefik through a `HelmChartConfig` in the bootstrap stack
(enabling metrics and the dashboard, and running it where ServiceLB runs so it sees clients' real IP
addresses: see [Nodes](#nodes)), and to write JSON access logs that Alloy sends to Loki (see
[HTTPS](./https.md#access-logs)). k3s's local-path provisioner is disabled (`disable: [local-storage]` in the
inventory), because k3s re-applies its packaged manifests on every start and kept making local-path the default storage
class again. Longhorn is the only storage class.

k3s's own CoreDNS is replaced by the upstream CoreDNS chart, with one replica per location, each answering its own
location's lookups (`trafficDistribution: PreferSameZone`), so DNS keeps working on both sides when the WireGuard link
is down. Ansible ([roles/omelette.coredns](../roles/omelette.coredns/)) puts a `coredns.yaml.skip` file and a
`HelmChart` in k3s's manifests directory, and k3s's helm-controller installs it, so a new cluster has DNS before
Terraform runs. Never add `coredns` to k3s's `disable` list: that deletes the objects the chart adopted from k3s. See
[ADR 015](./adr/015-run-coredns-from-its-helm-chart-installed-by-k3s.md).

### Pod Security

Every namespace has a [Pod Security](https://kubernetes.io/docs/concepts/security/pod-security-standards/) level,
which Pod Security Admission enforces when pods are created. Terraform sets it as a label where it creates the
namespace, and [tfmodules/pod-security](../tfmodules/pod-security/) labels the namespaces k3s creates.

- **`baseline`** is the default. Trivy's `k8s-pss-restricted` compliance report shows how far each workload is from
  `restricted`.
- **`privileged`** is for software that needs access to the host, with a comment by the label saying why:
  `kube-system` (ServiceLB), `longhorn-system`, `monitoring` (node-exporter and Alloy), `trivy-system` (node-collector)
  and `grist` (`SYS_PTRACE` for its sandbox). Only Terraform and cluster-admins create pods in these.
- **`host-network`** is for self-deploying apps that need host networking (`home-assistant`). Pod Security can't allow
  host networking without allowing everything, so the namespace is `privileged` and a ValidatingAdmissionPolicy
  enforces the rest of `baseline`. Apps never get plain `privileged`, because their repos can create pods.

A new namespace gets `baseline` unless there's a reason it can't. To check what a level would reject before setting
it, run `kubectl label --dry-run=server --overwrite ns <namespace> pod-security.kubernetes.io/enforce=baseline`, which
changes nothing and lists the running pods that would be refused. It only sees pods that exist now, so think about
Jobs and Helm hooks that come and go.

### Resource requests

Every container should set CPU and memory requests. The scheduler places pods by what they request, not what they
use, so with only two nodes a pod with no requests can land on a node that's already full and starve everything else
on it. Set them with the chart's own `resources` value, sized from what the container has actually used rather than
guessed:

- **Memory request**: the p95 working set without active page cache, plus about 20% headroom. The working set includes
  files the container has read more than once, which the kernel can reclaim, so it overstates what a container that
  reads a lot of files needs.
- **CPU request**: the p95 usage, and at least `10m`.

Almost everything runs on strix ([placement](#placement)), so strix is where room runs out. In December 2026, after
moving everything there, its pods requested 35 GiB of its 64 GiB allocatable memory (54%) and 4.8 of 12 CPUs. The
memory that isn't requested is also strix's page cache, which keeps the volumes (all local now) fast. If it gets
tight, let more stateless workloads tolerate grimhilde's taint rather than squeezing requests.

Prometheus keeps 10 days of metrics, so use all of it, and make sure it covers the busy times (backups and Renovate
updates). Query it in Grafana Explore, or through the port-forward in
[diagnosing issues](./diagnosing-issues.md#port-forwards):

| Question                                         | PromQL                                                                                                                                         |
|--------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------|
| p95 memory working set of each container without active page cache, in MiB | `max by (pod, container) (quantile_over_time(0.95, (container_memory_working_set_bytes{namespace="<namespace>", container!=""} - container_memory_total_active_file_bytes{namespace="<namespace>", container!=""})[10d:5m])) / 2^20` |
| p95 CPU of each container, in millicores         | `max by (pod, container) (quantile_over_time(0.95, rate(container_cpu_usage_seconds_total{namespace="<namespace>", container!=""}[5m])[10d:5m])) * 1000` |

Limits are deliberately left off:

- **No CPU limits.** A CPU limit throttles the container even when the node has CPU to spare, which shows up as slow
  responses and failing probes rather than anything obvious. Requests already share CPU fairly when a node is busy.
- **No memory limits by default.** A limit protects the node from a runaway container, but the container is OOM-killed
  as soon as it reaches it, and a limit sized from today's usage is easy to outgrow. Without one, a container can use
  memory the node has free, and when the node runs short, the containers furthest over their requests go first. Set a
  limit only where the software sizes itself to it (the size of Loki's memcached caches, for example), or where it runs
  code that users supply (Grist's formulas), with the request as the floor.

**Check capacity per node, not for the cluster as a whole.** grimhilde has 32 GB of memory and strix 64 GB, and many
pods can only run on one of them: anything pinned to `xdc` (Traefik, outbound mail, the game servers), each CNPG
database's primary and replica (kept in different locations), and apps that run in the same location as their
database's primary. A pod that doesn't fit stays `Pending`.

Not everything fits on grimhilde, and most pods don't tolerate its taint anyway, so while strix is rebooting they wait
for it. That's accepted: public sites and game servers are down then anyway, as Traefik and the load balancer only run
on strix. For the same reason, `KubeMemoryOvercommit` is turned off. It fires whenever everything's requests wouldn't fit after losing the
biggest node, which on coven is always. `KubePodNotReady` still warns about a pod left `Pending` for 15 minutes.

To see what each node has left:

```shell
kubectl describe nodes | grep -A 8 'Allocated resources'
```

or, as a fraction of each node's allocatable memory (use `pod_cpu` and `resource="cpu"` for CPU):

```promql
sum by (node) (cluster:namespace:pod_memory:active:kube_pod_container_resource_requests)
  / on (node) kube_node_status_allocatable{resource="memory"}
```

When adding a workload, start from the chart's suggested resources or what it used on the testlab, check the node it
will run on has room, and resize from Prometheus once it has run on coven for a week. `ContainerMemoryAboveRequest`
fires when a container's weekly p95 is well above its request, as a prompt to resize it. Containers with no requests
at all show up in Trivy's reports instead. Self-deploying apps set their own requests in their own repos (see
[deploying apps](./deploying-apps.md#resource-requests)); their namespaces have no default requests.

## Nodes

The cluster has two nodes, both with swap disabled:

| Node     | Kubernetes node name        | Role                      | OS              | Location                                                       | Label `coven.omelette.gay/location` |
|----------|-----------------------------|---------------------------|-----------------|----------------------------------------------------------------|-------------------------------------|
| strix    | `strix.xdc.omelette.gay`    | Controller (k3s server)   | Rocky Linux 9   | Hetzner dedicated server, FSN1-DC15 datacentre, Germany (RAID-1) | `xdc`                               |
| grimhilde | `grimhilde.gs.omelette.gay` | Worker (k3s agent)       | Rocky Linux 10  | Chris's old Mac Mini on the home network      | `gs`                                |

grimhilde runs Rocky Linux 10 because Rocky 9 wouldn't install on its hardware. The nodes are on different OS major
versions, so the kernel, package versions and some host tooling differ between them. Keep this in mind for problems
that only affect one node, or that started after an OS update on one node.

- There is **only one controller**, so the control plane is a single point of failure. If strix is down, the
  Kubernetes API is down.
- The controller is not tainted, so it runs normal workloads as well as the control plane. grimhilde is tainted
  `coven.omelette.gay/location=gs:NoSchedule`, so only pods that tolerate it run there: what needs the home network,
  per-node agents, the CNPG standbys and some stateless operators (see
  [ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)).
- The k3s datastore is **SQLite** (`/var/lib/rancher/k3s/server/db/state.db`), not etcd. A snapshot of it is uploaded
  to `gs://coven-backups/k3s/strix/` every 6 hours by the `k3s-datastore-backup` systemd timer on strix. See
  [backups and recovery](./backups-and-recovery.md#k3s-control-plane--sqlite-state).
- kine, k3s's SQLite layer, writes to the datastore constantly (mostly lease renewals), so anything that holds the
  database open or locks it for long will stall the API server's writes. When that happens, controllers that use
  leader election (CNPG, barman-cloud, the Longhorn CSI sidecars) fail to renew their leases and restart, on both
  nodes, and k3s logs `Slow SQL` warnings.
- Only strix has `svccontroller.k3s.cattle.io/enablelb=true`, so **all external traffic enters through strix**
  (public IPs 168.119.4.112 and 2a01:4f8:242:4f21::2), including traffic for pods running on grimhilde.
- **Traefik runs on strix too**, pinned to nodes with the same label. Its Service uses `externalTrafficPolicy: Local`,
  so kube-proxy doesn't rewrite the client's address on the way in, and apps see real IP addresses in
  `X-Forwarded-For` (with `Cluster`, they saw a 10.42 address). `Local` only sends traffic to a Traefik pod on the node
  it arrived at, which is why Traefik has to be where ServiceLB is. While strix is rebooting, Traefik has
  nowhere to run, so public sites are down until strix is back.
- Outbound mail, which must use the datacentre IP, is pinned to `coven.omelette.gay/location=xdc`. The game servers
  are pinned to `svccontroller.k3s.cattle.io/enablelb=true`, next to the load balancer they're reached through.
- **Monitoring is pinned to the control plane, strix**: Prometheus, Alertmanager, Loki (with its gateway, caches and
  RustFS store), through `observability_node_labels` (`node-role.kubernetes.io/control-plane=true`) in both stacks. With
  only two sites, nothing can tell whether the other node or just the WireGuard link died, so when the link breaks
  strix's side wins: the cluster is down without strix anyway. Monitoring then keeps running and alerting from strix,
  and grimhilde's logs and metrics are missing until the link is back. It's a requirement rather than a preference, so
  monitoring is down while strix is rebooting, as public sites already are.
- Each node also has the standard `topology.kubernetes.io/zone` label, set to the same value as its location. Each
  database's preferred zone refers to it, and Longhorn and the scheduler read it too.
- See [names and numbers](./names-and-numbers.md) for naming conventions and IP ranges.

The inventory for these hosts is in [coven/inventory/](../coven/inventory/).

### Placement

Where pods run is decided by node labels, by grimhilde's taint, and for storage by the zone of each volume's single
Longhorn replica ([ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md), whose table gives
the rule for each kind of workload).

| Label or taint | Set on | Used by |
|---|---|---|
| `coven.omelette.gay/location` (`xdc`, `gs`) | Both nodes | What has to be in a location: Home Assistant and the Matter server (`gs`), outbound mail and the dead man's switch |
| `topology.kubernetes.io/zone` (same values) | Both nodes | Each CNPG cluster's preferred zone, Longhorn's zonal volumes and the PVs' node affinity |
| `svccontroller.k3s.cattle.io/enablelb=true` | strix | ServiceLB, Traefik and the game servers |
| `node-role.kubernetes.io/control-plane=true` | strix (by k3s) | Monitoring |
| Taint `coven.omelette.gay/location=gs:NoSchedule` | grimhilde | Keeps everything else off it |

- **Most workloads have no placement rule**: the taint keeps them on strix, along with their volumes.
- **What tolerates the taint:** what needs the home network (Home Assistant, the Matter server, Home Assistant's
  database), the dead man's switch, the per-node agents (Alloy, Loki's canary, node-exporter, Longhorn's own
  components, Trivy's node collector), the CNPG instances, and stateless operators and jobs that can run anywhere
  (cert-manager, external-dns, External Secrets, the CNPG and MariaDB operators, CoreDNS, Trivy's scans). Only
  stateless, internal workloads tolerate it without needing to be at home. In this repo, the taint is
  `location_taint` in each stack, and restore tests tolerate it if they're given a zone; the self-deploying apps set
  their own.
- **A volume stays in the zone it was created in.** The default StorageClass makes one replica, in the zone of the node
  its first pod is scheduled to, and gives the PV node affinity for that zone. Moving a volume means cloning
  it (see [moving a volume to another zone](./backups-and-recovery.md#moving-a-volume-to-another-zone)).
- **Every node needs a `topology.kubernetes.io/zone` label**, set in its `host_vars` with `node-label`. Without one,
  Longhorn creates zonal volumes with no topology, and only logs a warning. A new node at home also needs the taint
  (`node-taint` in its `host_vars`). k3s adds a new `node-label` to an existing node when it restarts, but doesn't
  remove one that's taken out of `host_vars`: use `kubectl label node <node> <label>-` for that.

## Networking

- The two nodes are in different locations, connected over the internet. strix runs a WireGuard interface (`wg0`)
  which connects to the home router (janus, `janus.gs.omelette.gay:59384`), giving strix the address
  192.168.178.203 on the home LAN (192.168.178.0/24). grimhilde is on that LAN directly at 192.168.178.36.
- strix's k3s `node-ip` is its WireGuard address, and **flannel (pod networking) runs over `wg0`**. This means all
  node-to-node traffic, including Longhorn replication and pod-to-pod traffic, goes over the tunnel and the home
  internet connection.
- The tunnel uses an MTU of 1392 and TCP MSS clamping (to 1220) on strix's public interface, which were added to fix
  connectivity problems in the cluster.
- If the tunnel, the home internet connection or janus goes down, grimhilde will become `NotReady`, and anything
  running there will be unreachable. Expect `WireguardPeerDown`, `LonghornNodeDown` and failing HTTP probes to fire
  together in that case. Only Home Assistant's volumes and the CNPG standbys are on grimhilde, so nothing on strix
  loses its storage; Home Assistant's database fails over to its standby on strix.

### How people and automation reach the nodes

grimhilde has no public address, so how you reach it depends on where you are:

| From                      | strix                                   | grimhilde                                                       |
|---------------------------|-----------------------------------------|-----------------------------------------------------------------|
| The home network (where we normally work from) | `strix.xdc.omelette.gay` over the internet | Directly on the LAN at 192.168.178.36 (`grimhilde.gs.omelette.gay`) |
| GitHub Actions            | Over the internet                       | Through a WireGuard tunnel to janus, which the workflow brings up |
| Anywhere else             | Over the internet                       | Not directly reachable; jump through strix, which is on the home LAN via its own tunnel |

The Ansible job (in [.github/workflows/configure-hosts.yml](../.github/workflows/configure-hosts.yml)) brings up its own
WireGuard peer (192.168.178.204) to janus before running the playbook, so it can reach grimhilde, and takes it down
again afterwards. A concurrency group stops two runs using the peer at once. If that tunnel can't be established (for
example because janus or the home internet connection is down), it will fail. The Terraform jobs
only talk to the Kubernetes API on strix, Vault and cloud APIs, so they don't need the tunnel.

## Platform services

| Concern              | What we use                                                                                     |
|----------------------|--------------------------------------------------------------------------------------------------|
| Ingress / reverse proxy | Traefik (k3s built-in). See [HTTPS](./https.md)                                              |
| TLS certificates     | cert-manager, `letsencrypt` ClusterIssuer (prod), `vault` issuer for the testlab                  |
| DNS                  | Hetzner DNS; zones in Terraform, records from Ingresses created by external-dns                 |
| Block storage        | Longhorn, one replica per volume in the zone of the node it was created on ([ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)), best-effort data locality, otherwise Longhorn's default settings |
| Object storage       | RustFS (S3-compatible), for Loki, GlitchTip, Vikunja, Grist, Outline and chrisn.xyz. Each store sends metrics to Prometheus over OTLP |
| PostgreSQL           | CloudNativePG clusters, backed up to GCS via barman-cloud                                       |
| MySQL                | MariaDB operator, physical backups to GCS                                                       |
| Secrets              | Vault (manual unseal, no auto-unseal), synced into k8s by External Secrets Operator             |
| SSO                  | Keycloak, realm `omelette.gay` for users, `master` for admin                                     |
| Outbound email       | Postfix relay at `mail.mail.svc.cluster.local:587`                                               |
| Metrics & alerting   | kube-prometheus-stack (Prometheus, Alertmanager, Grafana, node-exporter, kube-state-metrics)     |
| Logs                 | Loki (single binary) with Alloy collecting pod logs, systemd journals, Kubernetes events and API audit logs |
| HTTP uptime checks   | Prometheus blackbox exporter, configured with `Probe` resources                                 |
| App error tracking   | GlitchTip (errors.omelette.gay)                                                                  |
| Vulnerability scanning | Trivy Operator                                                                                |
| Backups              | Everything goes to the `coven-backups` GCS bucket (europe-west2). See [backups and recovery](./backups-and-recovery.md) |

## Access and authentication

- **kubectl, normally**: run `./login.sh --coven`. This logs in to Vault via Keycloak SSO and gets a short-lived
  Kubernetes service account token from Vault. **It only works while Vault is unsealed and Keycloak is up.**
  The login is **interactive**: `vault login -method=oidc` opens a browser window where a human signs in to Keycloak,
  and the script waits until they have. An AI agent can't complete this itself, so a human has to run `login.sh`.
  Once they have, the token is saved in the `coven` kubeconfig context and the agent can use `kubectl` and `helm`
  as normal. When the token expires, `kubectl` fails with `Unauthorized`. The agent should then ask a human to run
  `login.sh` again, and not switch to `bootstrap-auth.sh`.
- **kubectl, when Vault or Keycloak is down**: run `./bootstrap-auth.sh --coven`. It SSHes to strix and copies the
  k3s admin client certificate from `/etc/rancher/k3s/k3s.yaml` into your local kubeconfig, so it doesn't need Vault.
  These credentials are full cluster-admin and long-lived, so only use them when `login.sh` won't work, and switch
  back to `login.sh` once Vault is available, which replaces them. You can also SSH to strix and run `sudo k3s kubectl ...` there.
- **SSH**: users in the `ssh_users` group var can SSH to the hosts and have passwordless sudo. See
  [How people and automation reach the nodes](#how-people-and-automation-reach-the-nodes) for which host is
  reachable from where.
- **Grafana**: https://monitoring.coven.omelette.gay, SSO-only (the login form is disabled).
- **Vault UI**: https://vault.coven.omelette.gay (see the README for how to log in).
- **Prometheus, Alertmanager, Loki, the Traefik dashboard and the Longhorn UI are not exposed to the internet** -
  use `kubectl port-forward` to reach them.

## CI and its credentials

CI is admin over the cluster, Vault and GCP: a Terraform plan has to read secrets that lead back to admin, so even a
plan is effectively admin, and so is approving one. So credentials are gated on which workflow is running, not just
which repository ([ADR 006](./adr/006-gate-ci-credentials-by-workflow-and-environment.md)).

**Only `main`'s copy of three reusable workflows gets credentials.** The workflows that run on events call them at
`@main`:

| Reusable workflow | Environment | Vault roles | Called by |
|---|---|---|---|
| [tfplan-stack.yml](../.github/workflows/tfplan-stack.yml) | `coven-plan` or `coven-plan-review` | `coven-tfplan`, `github-coven-tfplan` | `tfplan.yml`, on pull requests |
| [tfapply-stack.yml](../.github/workflows/tfapply-stack.yml) | `coven` | `coven-tfapply`, `github-coven-tfapply` | `tfapply.yml`, on push to `main` |
| [configure-hosts.yml](../.github/workflows/configure-hosts.yml) | `coven` | `coven-configure-hosts` | `tfapply.yml`, after the stacks, on push to `main` |

- **The Vault roles and GCP principals are bound on three claims** that GitHub puts in the job's OIDC token, which no
  workflow can change: `repository_id` (coven's ID, so a new repository with the same name gets nothing),
  `job_workflow_ref` (`omelette-gay/coven/.github/workflows/<file>@refs/heads/main`) and `environment`. The Vault roles
  are in [tfmodules/stack-platform/vault.tf](../tfmodules/stack-platform/vault.tf) and
  [coven/platform/githubactions.tf](../coven/platform/githubactions.tf). The GCP principals use their own provider,
  `coven-github-actions`, in [coven/bootstrap/githubactions.tf](../coven/bootstrap/githubactions.tf).
- **A pull request can't get credentials by editing the workflows.** Calling its own copy of a reusable workflow, a
  branch's or a tag's, copying the steps into the caller, or adding a new workflow that asks for an environment all
  give a different `job_workflow_ref` or no `environment`, so Vault and GCP refuse them. The ruleset on `main` makes
  sure code only gets there through a merged pull request.
- **A pull request can change what runs with the credentials.** The reusable workflows only check out the code and
  call a composite action in [.github/actions/](../.github/actions/), which runs from the pull request's checkout, as
  does the Terraform code. So pull requests test the composite actions, but changes to the reusable workflows
  themselves only run once they're merged.
- **GCP:** the plan and apply principals get `roles/editor`, the k3s token, read-only access to the workload identity
  pools and the roles in apps' own projects. The apply principal can also change the IAM policy of the `coven-backups`
  bucket, and nothing else in it, so that each service's backup access can be set up with the service. The host playbook
  only gets the k3s token. CI can't change either pool, so it can't loosen its own conditions: both pools are applied by
  a project owner from their own machine, and CI's apply then finds nothing to change.

### The environments

The environments and rulesets are configured in GitHub, not in code.
[working-in-public.md](./working-in-public.md#repository-settings) has the exact settings and how to check them.

| Environment | Rules | Used by |
|---|---|---|
| `coven` | Only `main`. Holds the WireGuard and SSH secrets | apply and the host playbook |
| `coven-plan` | No reviewers | plans of pull requests from this repository, opened and triggered by Chris or Meg |
| `coven-plan-review` | Chris or Meg must approve, and admins can't bypass it | every other plan, including Renovate's |

`tfplan-stack.yml` chooses between the plan environments from the event, never from inputs: it's `coven-plan` only for
a `pull_request` event whose head repository is this one, and where both the pull request's author and the user who
triggered the run (`github.actor_id`) are Chris (462992) or Meg (116823812). Anything else, such as a Renovate pull
request, a push to someone else's pull request, or a re-run of a Renovate run, waits for approval.

### Approving plans

**Approving a plan gives admin to the code in that pull request**, and admin can make itself permanent (new Vault
tokens, Kubernetes service account tokens, GCP service account keys). A bad approval means rotating Vault,
Kubernetes, GCP, Hetzner and Keycloak credentials. Most of these are Renovate's: about one per weekly bundle, plus
separate updates and rebases. Before approving, from the run's page (**Review deployments**):

- Read the whole diff, not just the description. For a rebase, check what changed since the last plan you approved.
- Look hardest at anything that runs code in CI: provider and module versions and lock files, chart versions,
  action versions and anything in `.github/`, `data "external"` and other scripts.
- If anything's unexpected, reject it. A rejected plan changes nothing.

### Plan output

Plans run on the pull request merged with `main`, so `tfplan.yml` first waits for any deploy of `main` to finish.
Otherwise a merge that's still deploying shows up in every plan. After an hour it plans anyway, with a warning. A plan
made before a merge doesn't include it until the pull request is updated.

Plans are public, as they're posted on pull requests. The plan job writes the plan to a file rather than the log, and
scans it with a pinned gitleaks and the rules in
[gitleaks.toml](../.github/actions/terraform-plan/gitleaks.toml), which are gitleaks's own plus a few exceptions for
lines that can't hold a secret, such as the algorithm of a new service account key. If gitleaks finds anything, only
the changed resource addresses and actions are posted, and the job fails: look at the plan locally
(`./terraform.sh --coven plan <stack>`) to see what it found. A separate job
with no cloud credentials posts the comment and the job summary, treating the plan as untrusted text.

After the scan, the plan is trimmed to make it quicker to review: the changed resources are listed first, and the
`metadata` of each updated `helm_release` is hidden, as Terraform prints all of the release's old notes and values
there on any update. Run the plan locally to see it untrimmed.

### Checking the gate

The rulesets and environments are repository settings, not code, so if one is changed the gate quietly goes. Check
them after changing settings, and now and then:

```bash
gh api repos/omelette-gay/coven/rulesets --jq '.[] | {name, target, enforcement}'
gh api repos/omelette-gay/coven/environments --jq '.environments[] | {name, protection_rules, deployment_branch_policy, can_admins_bypass}'
gh api repos/omelette-gay/coven/environments/coven/deployment-branch-policies --jq '.branch_policies[].name'
```

Expect: a `main` branch ruleset with pull requests only and no bypass actors, and a tag ruleset blocking `main`; `coven`
limited to `main`; `coven-plan-review` with Chris and Meg as required reviewers and `can_admins_bypass` false. Fork pull
requests from outside contributors must also need approval to run (Settings → Actions → General).

## Alerting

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
  [inhibited alerts](./diagnosing-issues.md#inhibited-alerts). Grafana-managed alerts also go to the same Discord
  channel.
- The Discord messages use our own templates in
  [tfmodules/stack-platform/templates/](../tfmodules/stack-platform/templates/), as the title and message of the
  `AlertmanagerConfig` in `monitoring.tf`: the title is the severity (as an emoji) and the alert's name (chain
  groups are titled after the chain and the cause, with causes listed first), and the
  message is its `summary`, `description`, the labels that identify the affected thing, and links to Grafana's view of
  the alert, the `dashboard_url` annotation and the `runbook_url` annotation. A broken template can stop notifications
  altogether, so test a change with `amtool template render` (`--template.data` takes the
  [webhook data layout](https://pkg.go.dev/github.com/prometheus/alertmanager/template#Data) as JSON) before merging.
  Rules should have a `summary` and `description`, and a `runbook_url` (a section of
  [diagnosing-issues.md](./diagnosing-issues.md)) and `dashboard_url` where they help.
- We acknowledge alerts with silences made in Grafana, as
  [diagnosing-issues.md](./diagnosing-issues.md#acknowledging-an-alert-silences) describes.
- The exception is the always-firing `Watchdog` alert, which Alertmanager sends every minute to
  [this-is-fine](../tfmodules/this-is-fine/) on grimhilde instead, as a heartbeat. If the heartbeats stop for 5
  minutes, this-is-fine posts to Discord itself, so we hear when strix, Prometheus, Alertmanager or the WireGuard link
  stops, which nothing else would tell us. **Never silence `Watchdog`**: that stops the heartbeats too.
- Host-level metrics that aren't available from a normal exporter are written by systemd timers into
  `/run/node-exporter/*.prom` on each host and read by node-exporter's textfile collector (`node_reboot_required`,
  `wireguard_*`, `k3s_datastore_backup_*`).

## Maintenance that happens automatically

These are worth knowing about as they can explain alerts and restarts:

- **OS updates** are applied automatically by `dnf-automatic`. Nodes are not rebooted automatically; when one needs
  rebooting, `NodeNeedsRestarting` fires and a human runs [plays/rolling-reboot.yml](../plays/rolling-reboot.yml)
  (which cordons, reboots and uncordons each node in turn, with no drain: the kubelet stops pods in priority order as
  the node shuts down, and cordoning makes CNPG switch the node's primaries over, which the switch-to-preferred-zone job
  reverses once it's uncordoned). The playbook waits for the primaries to leave a node before rebooting it, and for every
  database to be healthy with its primary back in its preferred zone before starting on a node. While a node is
  cordoned, `NodeCordoned` holds back the alerts the reboot sets off (see
  [diagnosing-issues.md](./diagnosing-issues.md#nodecordoned)).
- **Longhorn backups** of labelled volumes run at 07:30 and 19:30 UTC, keeping 14.
- **CNPG and MariaDB backups** run on per-database schedules defined in their Helm values.
- **PostgreSQL restore tests** run at 01:00 UTC in `postgres-restore-test`, on grimhilde, for a different database each
  night. Each makes a scratch CNPG cluster for a few minutes (see [backups and
  recovery](./backups-and-recovery.md#testing-restores)).
- **MariaDB restore tests** run at 02:00 UTC in `mariadb-restore-test`, on grimhilde, on Tuesdays (`chrisn-xyz`) and
  Thursdays (`whereisthenorthreally`). Each makes a scratch MariaDB for a few minutes (see [backups and
  recovery](./backups-and-recovery.md#testing-mariadb-restores)).
- **Volume restore tests** run at 05:00 UTC in `volume-restore-test`, on grimhilde, once a month for each volume (see
  [backups and recovery](./backups-and-recovery.md#testing-volume-restores)).
- **PostgreSQL image updates** arrive in the weekly Platform Renovate PR as a new commit of the CNPG image catalog
  (see [ADR 009](./adr/009-take-postgres-images-from-a-shared-image-catalog.md)). Once merged, the operator rolls every
  database whose image changed, five minutes apart, with a switchover each, so expect brief primary changes and
  restarts across all the Postgres clusters.
- **CNPG primaries are switched back to their preferred zone** (the `coven.omelette.gay/preferred-zone` label, see
  [ADR 013](./adr/013-run-everything-on-strix-with-one-local-longhorn-replica.md)) by the `switch-to-preferred-zone`
  CronJob in `cnpg-system`, every five minutes, after a rolling update, a failover or a cordon has moved them. Each
  switch-back is a switchover, so expect a brief primary change after a node comes back.
- **k3s datastore snapshots** are taken on strix every 6 hours (00:00, 06:00, 12:00 and 18:00 UTC, plus up to 30
  minutes of random delay), and kept for 14 days.
- **Backup service account keys** (one per service) are rotated every 30 days by Terraform, which rewrites the secrets
  in Vault; the External Secrets Operator then syncs them into k8s.
- **Renovate** raises PRs for new chart, provider and Ansible collection versions, and for k3s when its stable channel
  moves on; once merged these deploy straight away. A k3s PR upgrades Kubernetes and everything k3s packages (Traefik,
  helm-controller), so read its release notes and open issues first.

## Testlab

There is also a single-node Vagrant VM ("testlab", inventory in [testlab/](../testlab/)) used to test changes. It
uses `testlab.omelette.gay` hostnames, Vault-issued certificates instead of Let's Encrypt, and local Terraform state.
Alerts come from production (coven) unless stated otherwise.

**New features should be built and tested in the testlab first**, before they go to coven. This covers things like
new services, new Terraform modules and changes to Ansible roles. Bug fixes for
problems on coven don't need to go through the testlab first. When suggesting a fix while diagnosing an issue,
treat it as a bug fix; if the fix needs something new to be built, say that it should be tried in the testlab first.
See the [README](../README.md#testlab) for how to set up the testlab.

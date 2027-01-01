# 017: Deny traffic between namespaces by default, with NetworkPolicies each namespace owns

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-29 |
| **Related** | #139 (the work), #129 (security hardening), #395 (limiting what app repos can deploy), #396 (Home Assistant's networking), [ADR 013](./013-run-everything-on-strix-with-one-local-longhorn-replica.md) (what runs on grimhilde), [ADR 010](./010-run-grists-full-edition-with-a-gvisor-formula-sandbox.md) (Grist's own policy) |

## Context

Any pod can connect to almost any other pod, including Vault, Keycloak and the databases. A few namespaces already have
policies (Longhorn's from its chart, Grist, Outline, Valkey, the dead man's switch and the restore tests), but nothing
applies by default. So a flaw in one public site gives an attacker a route to everything else in the cluster.

We want to protect against two things: a compromised pod, such as a hacked public site, and a compromised app repo or
deploy workflow. NetworkPolicies protect against the first. The second also needs rules on what an app can deploy, which
#395 covers. We accept the risk of someone using an admin's live credentials or GitHub account.

k3s enforces NetworkPolicies with an embedded copy of kube-router's controller, which is on by default. We tested it
in throwaway namespaces, on the testlab and between strix and grimhilde. It refuses and allows what it should, in both
directions across the WireGuard link. Some of how it works shapes this decision:

- **Policies only add access.** Once a policy selects a pod, traffic is refused unless some policy allows it. No policy
  can take away what another allows.
- **The namespace receiving the traffic decides.** An app that can write policies in its own namespace can let others
  in, but can't let itself into another namespace.
- **A pod always accepts traffic from the node it's on**, which is how kubelet probes keep working. Host-network pods
  count as the node, so every pod on their node accepts them, whatever its policies say.
- **Host-network pods can't be selected**, either to protect them or to allow them. On another node, their traffic and
  the API server's comes from that node's address on the pod network, which a policy has to allow by IP.
- **Connections that are already open carry on** when a policy is added.
- **A pod is unfiltered until the controller first syncs it**, each time one starts. That's normally a moment, but
  longer just after a node starts.

## Decision

**Every namespace refuses traffic from other namespaces unless a policy in code allows it.** The aim is to protect
pods from their neighbours, so that one compromised pod can't reach the rest of the cluster.

### Ingress

- **Every namespace denies ingress by default**, including new ones. Where a chart brings its own policies, as
  Longhorn's does, the default deny goes alongside them.
- **Pods in the same namespace can reach each other by default**, through a separate policy that a namespace can leave
  out. Namespaces with tighter policies, such as Grist's and Outline's, leave it out, because it would undo them. We
  tighten others where it's worth it: databases, and namespaces that several apps share.
- **An allow for another namespace always names that namespace and a port**, and the pods in it where we can. A pod
  label alone isn't enough, as any app can put any label on its pods.
- **`kube-system` is the exception**, as it runs what everything else depends on and takes traffic from outside. Only
  Traefik's dashboard has a policy there. Game servers accept players from anywhere, on their game ports only. Any other
  exception needs a comment saying why.

### Who owns what

- **This repo denies.** It creates every namespace, so it adds the default deny there, in
  the `namespace` module, so a new app is protected even if nobody thinks about it.
- **Whoever deploys the workload allows.** For services in this repo, that's the service's module. Self-deploying apps
  put their allows (Traefik, Prometheus, their database's operator) in their own Helm charts, next to the ports and
  labels they refer to.

An existing app's allows are deployed before its namespace's deny is turned on.

Egress is different, as an app's own allows would undo its limits. Where nothing in a namespace connects out, this repo
denies all its egress, and an admission policy stops the app allowing any.

### Egress

**Egress isn't denied by default**, but we limit it where that's cheap:

- Pods can't connect to the home network, which the node firewall refuses (see
  [ADR 019](./019-filter-traffic-to-the-nodes-with-our-own-nftables-table.md)).
- Pods that never need to connect out, such as static sites, have no egress.
- Services that make requests on users' behalf can't reach private addresses, as Grist and Outline already can't.

### Host networking

**Self-deploying apps shouldn't use host networking, because policies can't limit it.** Home Assistant and the Matter
server are the only ones that do, to find devices at home. The aim is to give each its own address on the home network
instead, and then remove the `host-network` Pod Security exception (#396).

Until then, the exception means access to the home network: it will only admit pods that select
`coven.omelette.gay/location=gs`, for host ports as well as host networking. Otherwise an app with the exception could
run a pod on strix and reach every pod there.

## Alternatives considered

**Protect only the most sensitive namespaces**, as #139 first proposed (Vault, Keycloak and the databases). It's less
work and covers the worst cases, but anything we forget, and anything new, stays open.

**Deny traffic within namespaces too.** It's the strictest option, but every app would need rules for its own
database, cache and object store. A namespace is nearly always one app, so most of the benefit comes from separating
namespaces.

**Keep every app's policies in this repo.** They'd be reviewed in one place, and an app couldn't loosen its own. But
they depend on ports and labels set in the app's repo, so a change there could break the app until this repo caught up.
By loosening its own policies, an app only lets others reach it.

**Deny egress by default.** It would also limit what a compromised pod can send out. But most apps need DNS and
something on the internet, whose addresses change, and NetworkPolicies can't match hostnames. That's a lot of rules to
maintain for less benefit than denying ingress.

**Keep host networking for Home Assistant, limited to grimhilde.** It's how things work today and needs nothing new. But
Home Assistant could still reach every pod on grimhilde, including part of Longhorn, which holds every volume. That's
too much to accept for good.

**Replace k3s's controller with Cilium or Calico.** Either would add features such as cluster-wide policies, and
Cilium can match hostnames. But it means replacing the cluster's networking, on both nodes and across the WireGuard
link, and running another critical component. The built-in controller does what this decision needs.

## Consequences

- **A compromised pod is contained** to its own namespace, what other namespaces allow it, what's public anyway, and
  what its egress lets it reach outside the cluster.
- **NetworkPolicies aren't enough to contain a compromised app repo**, which we also want to do. Its deploy role can
  create more than pods, and can remove its namespace's policies until Terraform next runs. Admission rules on what apps
  can deploy (#395) are the other half of this.
- **Home Assistant isn't contained either**, until it's off host networking.
- **A missing allow breaks something, perhaps not straight away.** Open connections hide it until they reconnect, and
  jobs that run weekly or monthly hide it for longer. Each rollout is one namespace or a small group, with its
  connections restarted to check it, and we fix forward. We don't log refused packets: k3s offers a sample of them, but
  reading it needs a service of our own on each node, which isn't worth it when we know what we just changed.
- **Some rules only matter when something moves between nodes.** The API server is on strix, so webhooks that can run
  on grimhilde must allow strix's address on the pod network, and Home Assistant's database must allow grimhilde's. The
  testlab has one node, so it can't show either. The addresses come from each node's pod range, so they're defined
  once, and change if a node is given a new range. Other traffic a node forwards may arrive from the same address, so
  these allows are for one port only.
- **Cutting off Vault or Keycloak could lock us and CI out.** Both are needed to log in. The way back is
  `sudo k3s kubectl` on strix, which needs neither, to delete the policy before reverting it in code.
- **Pods are briefly unfiltered when they start.** We accept that: these policies are one layer, not the only one.
- **A new app needs a policy before Traefik or Prometheus can reach it.** [Deploying apps](../deploying-apps.md) will
  have one to copy.

# 019: Filter traffic to the nodes with our own nftables table

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-31 |
| **Related** | #416 and #394 (the work), #129 (security hardening), [ADR 017](./017-deny-traffic-between-namespaces-by-default.md) (network policies), [ADR 018](./018-give-pods-home-network-addresses-with-multus.md) (pods on the home network) |

## Context

[ADR 017](./017-deny-traffic-between-namespaces-by-default.md) covers traffic to pods, but nothing covers the nodes
themselves. Anything that listens on a node can be reached from wherever the node can, unless it has its own login.

We used firewalld in 2024 and removed it because it didn't work with k3s on Rocky. We didn't write down what broke, but
there are two likely reasons: it also filters forwarded traffic, which is all pod and service traffic, and we had it
using iptables, where each reload cleared k3s's rules too.

Some facts shape how a firewall can work here:

- **Ports published by services never reach the node's own input rules.** k3s forwards them to pods first.
- **strix is on the internet and reaches grimhilde through a tunnel to janus.** Everything between the nodes arrives on
  one interface on each.

## Decision

**Each node refuses inbound traffic unless a rule allows it**, on every interface, for IPv4 and IPv6. Ansible sets it up
([roles/omelette.firewall](../../roles/omelette.firewall/)).

- **Our own nftables table, loaded by our own systemd unit.** It never changes k3s's rules, and k3s doesn't change ours.
  Refusing a packet in our table is final, and accepting one still leaves it to k3s's rules and network policies.
- **Traffic from outside is filtered before k3s's port forwarding.** One list of ports then covers the node, NodePorts
  and load balancers. Pod and service addresses can't be reached from outside at all.
- **What's open depends on the inventory group.** Every node accepts SSH from anywhere. Controllers also accept the
  Kubernetes API and the load balancers' ports. Everything else is only for the other nodes, by address and interface.
- **Pods can only reach the ports on their node that they need**: the Kubernetes API, node-exporter and the kubelet.
- **Pods can't connect to the home network.** The only way for a workload to reach it is its own address there, from the
  [home-network-address](../../tfmodules/home-network-address/) module. The only exceptions are for the cluster itself: the
  other nodes' kubelets and node-exporters, and DNS on janus. We don't add any for apps.
- **Other outbound traffic isn't limited.**
- **New rules remove themselves unless they're confirmed.** Ansible loads them, then has to make a new SSH connection and
  reach the other nodes. If it can't, a timer on the node puts the old rules back after five minutes.
- **`firewall_mode: log` logs what would be refused** and lets it through, for finding out what a change would break.

SSH and the Kubernetes API stay open to the internet, because GitHub's runners don't have fixed addresses. Both need a
login.

## Alternatives considered

**firewalld.** It's Rocky's own, and newer versions work better alongside other nftables rules. But it still filters
forwarded traffic, so it would need to know about pod and service traffic, and it already failed us once.

**Rocky's `nftables.service`.** Stopping or reloading it clears every table, including k3s's.

**Hetzner's firewall for strix.** It would still work if the node's own failed. But it would be a second list of ports,
kept by hand outside this repo, and does nothing for grimhilde.

**Encrypt traffic between the nodes with flannel's WireGuard backend.** Each node would then prove who it is, instead of
being trusted by its address. It would put a second WireGuard tunnel inside the one we have, with smaller packets on a
link where we've already had to tune their size. What it adds is protection from a device at home that forges a node's
address, and we accept that risk.

**Block the home network with a NetworkPolicy in each namespace.** It could name the pods that are allowed. But policies
only add access, so one that allows everything except the home network would undo any tighter policy in the same namespace,
such as Grist's. Every namespace would need one, and an app could add its own policy to get round it.

**Firewall exceptions for apps that need the home network.** The firewall can't tell which pod is connecting, so an
exception for one would be for all of them.

**Replace flannel with Cilium or Calico**, which have host firewalls. ADR 017 already rejected replacing the cluster's
networking. It would be worth another look if we want outbound rules by hostname, add more nodes, find this too much to
maintain, or rebuild the cluster anyway.

## Consequences

- **A new load balancer needs its port adding in two places**: the app, and `firewall_public_tcp_ports` or
  `firewall_public_udp_ports` in the inventory. An app can't open another port to the internet by itself.
- **If the rules don't load at boot, the node starts without them.** We'd rather that than be locked out, and the failed
  systemd unit sets off an alert.
- **A device on the home network that forges a node's address is trusted as that node.**
- **The rules know k3s's and flannel's interface names** (`cni0` and `flannel.1`). If those change, pods are treated as
  outside traffic, which is refused.
- **A compromised pod can't reach devices at home**, unless it has its own address there. New namespaces are covered
  without doing anything, and an app's repo can't change it.
- **A workload that needs the home network has to run on grimhilde**, and needs an address reserved in janus. If many
  needed it, or one had to run on strix, this would be worth another look.
- **If janus's address changes, the firewall has to change too**, or DNS stops working on grimhilde.
- **Pods' own addresses on the home network aren't covered**, as that traffic doesn't pass through the node's rules. They
  have policies of their own ([ADR 018](./018-give-pods-home-network-addresses-with-multus.md)).
- **The testlab has one node**, so it can't show that traffic between nodes still works. The log mode covers that on
  coven first.

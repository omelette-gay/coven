# 018: Give pods that need the home network their own address on it, with Multus

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-30 |
| **Related** | #396 (the work), #143 (Asterisk, which needs it too), [ADR 017](./017-deny-traffic-between-namespaces-by-default.md) (network policies), [ADR 013](./013-run-everything-on-strix-with-one-local-longhorn-replica.md) (what runs on grimhilde) |

## Context

Home Assistant and the Matter server find devices with multicast and broadcast, which don't reach the pod network. So
they use host networking, which [ADR 017](./017-deny-traffic-between-namespaces-by-default.md) wants to end: network
policies can't limit host-network pods, and every pod on their node accepts them.

They need to be on the home network without being on the node's. Some facts shape how:

- **Home Assistant picks its interface by its route to mDNS's multicast address.** So its default route can stay on the
  pod network, with only multicast and broadcast sent to the home network.
- **Matter devices on Thread are reached over IPv6**, through routes that a border router advertises. The interface has
  to accept those routes, which Linux doesn't by default.
- **A node can't talk to its own macvlan interfaces.** The pod network still connects the two, so kubelet probes work.

## Decision

**Pods that need the home network stay on the pod network, and get a second interface on the home network** from Multus
and the macvlan plugin. Each has its own IP and MAC address, and other pods' network policies apply to it like any
other pod.

- **Multus only runs on grimhilde**, the node on the home network. strix's networking doesn't change.
- **We use the thin plugin**, which is a program the node runs for each pod, not a daemon that has to stay up.
- **Addresses are fixed in the network's definition**, one definition for each pod. They're also reserved in janus's
  DHCP server, so that it doesn't give them to anything else, but the pods don't use DHCP.
- **This repo decides who can join a network.** It makes the network definitions, and lists on each `Namespace` the
  ones its pods can use. An admission policy refuses everything else ([tfmodules/multus](../../tfmodules/multus/)).
  Multus has its own namespace isolation, but one of its annotations gets round it.

Once Home Assistant and the Matter server have moved, we remove the `host-network` Pod Security exception.

## Alternatives considered

**Keep host networking, with a firewall on grimhilde.** It needs no new component, but the rules would be separate from
our network policies and have to be kept in step with them, and host networking would still be available to an app.

**Relay mDNS to the pod network.** It only covers mDNS. Some devices use SSDP or their own broadcasts, and Thread needs
IPv6 routes. It's another service to run, too.

**Run them outside the cluster**, on their own machine or VM. That's the strongest separation, but loses how we deploy,
back up and monitor everything else.

**Get addresses over DHCP.** Multus can, but it needs another privileged daemon on the node, which forgets its leases when
it restarts. Pods also couldn't start while janus was down, and the plugin doesn't let us choose the routes.

**Multus's thick plugin.** It moves the work into a daemon, which can attach networks to running pods and has a metric
that counts the requests it handles. We don't need the first, and the metric adds nothing to our existing alerts, which
fire if Multus isn't running or pods can't start. Neither plugin reports a pod that's running without its network.

**Replace flannel with Cilium.** ADR 017 already rejected replacing the cluster's networking.

## Consequences

- **Network policies apply to Home Assistant and the Matter server**, on the pod network, and other pods' policies
  apply to them.
- **They don't cover the home network interface.** These pods can still reach everything at home. What can connect to them
  from home is limited by Multus's own kind of network policy, `MultiNetworkPolicy`, enforced by the controller in its
  chart. It leaves a pod unfiltered for a moment when it starts, and pods that search for devices need high UDP ports
  open. We chose it over a CNI plugin of our own, which could avoid both, because someone else maintains it.
- **Every new pod on grimhilde now depends on Multus**, even those with no extra network. If it's stopped, running pods
  carry on, but new ones wait for it. We chose that over letting pods start without the network they need.
- **Removing Multus takes a manual step on the node**, or no new pod can start there. See
  [its README](../../tfmodules/multus/README.md#when-multus-isnt-running).
- **A pod with an extra network has to be pinned to grimhilde.** Elsewhere it would start without the network, with only
  an alert (`PodMissingExtraNetwork`) to say so.
- **Addresses are recorded in two places**, here and in janus, and have to match.
- **Apps can't make their own networks.** Adding one means a change to this repo.

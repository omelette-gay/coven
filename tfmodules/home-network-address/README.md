# Home network address

Gives one pod its own address on the home network, as a second interface, `net1`, next to its normal one on the pod
network. It needs [Multus](../multus/) on the node. This is the only way for a workload to reach the home network: [the
firewall](../../roles/omelette.firewall/README.md#pods-and-the-home-network) refuses everything else.
[ADR 018](../../docs/adr/018-give-pods-home-network-addresses-with-multus.md) covers why.

This makes a `NetworkAttachmentDefinition` with a fixed IP and MAC address, so only one pod can use it at a time. To
use it:

1. Pick an address and [add it to the list](../../docs/names-and-numbers.md#pods-with-their-own-address), and reserve it
   in janus's DHCP server for the same MAC address.
2. Add this module's `name` output to `allowed_networks` on the pod's [namespace](../namespace/).
3. In the app, pin the pod to the node that has `node_interface`, and give it the annotation
   `k8s.v1.cni.cncf.io/networks: <name>`. Its rollout has to stop the old pod before it starts the new one. Every
   container, including init containers, has to drop the `NET_RAW` capability, or the pod is refused.

Multicast, broadcast and the home network's own addresses go through `net1`, and everything else through the pod
network. On IPv6, the pod uses whatever routes the home network advertises, including those to Thread networks.

NetworkPolicies don't cover `net1`, so this also makes a `MultiNetworkPolicy`, which [Multus's controller](../multus/#network-policies)
enforces. The home network can only connect to what's in `allowed_inbound`, which is empty by default. Replies and
ping are always allowed, and outbound traffic isn't limited. A pod that searches for devices with multicast or broadcast
needs UDP 32768 to 60999 too: answers come from each device's own address, so they don't count as replies.

The pod can't reach its own node's home network address, or the other way round.

A change to a network only takes effect when its pod restarts.

# Multus

Installs [Multus](https://github.com/k8snetworkplumbingwg/multus-cni), which gives pods extra network interfaces
alongside the normal pod network, and a policy that decides which namespaces can use which networks. Called by the
bootstrap stack. [ADR 018](../../docs/adr/018-give-pods-home-network-addresses-with-multus.md) covers why.

It uses RKE2's charts, as [k3s recommends](https://docs.k3s.io/networking/multus-ipams), set to k3s's directories. The
image also installs the standard CNI plugins, such as `macvlan`, on the node. Only nodes with `required_node_labels` get
it, and pods that use an extra network must be pinned to them: on any other node they start without it, with no error,
and the `PodMissingExtraNetwork` alert fires.

## Who can use a network

A network is a `NetworkAttachmentDefinition`, which [home-network-address](../home-network-address/) makes. A pod joins
one by naming it in its `k8s.v1.cni.cncf.io/networks` annotation. The `multus-networks` ValidatingAdmissionPolicy only
allows that if:

- the network is in the pod's own namespace
- it's in the `omelette.gay/allowed-networks` annotation on the `Namespace`, a list separated by commas
- the pod only gives its name, and doesn't ask for its own IP or MAC address
- all of the pod's containers, including init containers, drop the `NET_RAW` capability (or `ALL`), so that it can't
  pretend to be another device on the network

Terraform makes both the networks and the `Namespace`s. Apps can't change either, as their deploy role doesn't cover
them. The `v1.multus-cni.io/default-network` annotation, which replaces the pod network, is refused everywhere.

The policy checks changes, not what's already there. Taking a network off a list doesn't disconnect the pods using it.

## Network policies

NetworkPolicies only cover the pod network. The chart's
[controller](https://github.com/k8snetworkplumbingwg/multi-networkpolicy-nftables) enforces `MultiNetworkPolicy`s, the
same thing for extra networks, with nftables rules inside each pod. [home-network-address](../home-network-address/)
makes one for each address. Apps can't change them.

- **A pod starts without its rules**, and gets them a moment later. If the controller isn't running, that's not until
  it's back. Pods that already have their rules keep them.
- **Refused traffic isn't logged.** Set `network_policy_mode` to `log` to let everything through and log it instead,
  except on the ports used to discover devices: mDNS, SSDP and UDP 32768-60999. The node also needs `firewall_log_pod_networks: true` in its `host_vars`. Then:
  `sudo journalctl -k --grep "extra-network log"`.

## When Multus isn't running

Every pod that starts on a node with Multus goes through it, even with no extra networks, and it has to reach the API
server. Running pods aren't affected, but while Multus's own pod is stopped, new ones on that node wait in
`ContainerCreating` until it's back. Multus uses the host's network, so it doesn't wait for itself.
`KubeDaemonSetRolloutStuck` and `KubePodNotReady` fire after 15 minutes.

That's on purpose (`cleanupConfigOnExit = false`): otherwise a pod could start without its extra network. It also means
that **uninstalling Multus leaves its config behind, and no new pod can start on the node**. To remove it, delete the
release, then on each node:

```shell
sudo rm -r /var/lib/rancher/k3s/agent/etc/cni/net.d/00-multus.conflist /var/lib/rancher/k3s/agent/etc/cni/net.d/multus.d
```

Helm doesn't wait for Multus to be ready when it only runs on one node, as the chart lets one pod be unavailable. So a
deploy that breaks it still succeeds, and it's the alerts that show it.

# Firewall

Refuses inbound traffic to a node unless it's listed, using our own nftables table.
[ADR 019](../../docs/adr/019-filter-traffic-to-the-nodes-with-our-own-nftables-table.md) covers why it works this way.

The nodes trust each other by k3s's own settings: each accepts traffic from the other nodes' `node-ip`, arriving on its own
`flannel-iface`. So every node needs both in its
[host_vars](../../docs/adding-a-node.md#add-it-to-the-inventory), or the play fails before it changes any rules.

## Opening a port

Add it to `firewall_public_tcp_ports` or `firewall_public_udp_ports` in the inventory, which opens it to anyone. For a
load balancer, use the port people connect to, not the pod's.

Use a port below 30000 if you can. Kubernetes gives out 30000 to 32767 as NodePorts, so if you open one of those, another
app could claim the same number and be reachable from the internet when yours isn't running. Factorio's two ports are in
that range, and we accept that.

The app's namespace needs the port in its [allowed ports](../../tfmodules/admission-policies/README.md#ports) too.

When you remove an app, remove its ports here in the same pull request.

## Seeing what's refused

Refused packets are logged, up to a limit, with the prefix `omelette-firewall`:

```shell
sudo journalctl -k --grep omelette-firewall
```

In a log line, `IN` is the interface it arrived on, `SRC` the sender, and `DPT` the port it asked for. To see the rules
and how many packets have been refused, run `sudo nft list table inet omelette_firewall`.

## Pods and the home network

With `firewall_home_network` set, pods can only connect to the home network for what the cluster itself needs: the other
nodes' kubelets and node-exporters, and CoreDNS's lookups. Replies are always allowed.

Don't add exceptions for apps, as they'd apply to every pod. Anything else that needs the home network gets [its own
address on it](../../tfmodules/home-network-address/), which doesn't pass through these rules.

It has its own mode, `firewall_home_network_mode`, and its log lines start with `omelette-firewall home`. In one, `SRC` is
the pod's address.

## Changing the rules safely

Set `firewall_mode: log` to find out what a change would refuse without refusing it. Ansible puts the old rules back after
five minutes if it can't reconnect, or the nodes can't reach each other. With `--limit`, it can't check the other nodes, so
only change rules in a run that includes them all.

When a node changes to `enforce`, connections that are already open carry on, which hides a missing rule until they
reconnect.

To turn the firewall off in an emergency, run `sudo nft delete table inet omelette_firewall`. The next deploy or reboot turns it
back on.

# Firewall

Refuses inbound traffic to a node unless it's listed, using our own nftables table.
[ADR 019](../../docs/adr/019-filter-traffic-to-the-nodes-with-our-own-nftables-table.md) covers why it works this way.

## Opening a port

Add it to `firewall_public_tcp_ports` or `firewall_public_udp_ports` in the inventory, which opens it to anyone. For a
load balancer or NodePort, use the port people connect to, not the pod's.

## Seeing what's refused

Refused packets are logged, up to a limit, with the prefix `omelette-firewall`:

```shell
sudo journalctl -k --grep omelette-firewall
```

In a log line, `IN` is the interface it arrived on, `SRC` the sender, and `DPT` the port it asked for. To see the rules
and how many packets have been refused, run `sudo nft list table inet omelette_firewall`.

## Changing the rules safely

Set `firewall_mode: log` to find out what a change would refuse without refusing it. Ansible puts the old rules back after
five minutes if it can't reconnect, or the nodes can't reach each other. With `--limit`, it can't check the other nodes, so
only change rules in a run that includes them all.

When a node changes to `enforce`, connections that are already open carry on, which hides a missing rule until they
reconnect.

To turn the firewall off in an emergency, run `sudo nft delete table inet omelette_firewall`. The next deploy or reboot turns it
back on.

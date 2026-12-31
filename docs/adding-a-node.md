# Adding a node

What a new node needs before the host playbook runs on it, and what's easy to miss. The
[cluster overview](./cluster-overview.md#nodes) describes the nodes we have.

## Install the OS

Follow [bootstrapping](./bootstrapping.md) for [a Hetzner server](./bootstrapping.md#deploying-to-physical-hardware-on-hetzner)
or [any other machine](./bootstrapping.md#other-fresh-installs). It also covers running the playbook for the first time.

## Add it to the inventory

Add it to `coven/inventory/hosts`, in `k3s_controllers` or `k3s_agents` and in the group for its location. Then give it a
file in `coven/inventory/host_vars/`:

```yaml
hostname: example.gs.omelette.gay
ansible_ssh_host: 192.168.178.50 # what Ansible connects to

k3s_agent: # k3s's config, for controllers too
  node-name: "{{ hostname }}"

  # Where the other nodes reach this one, and the interface that address is on
  node-ip: 192.168.178.50
  flannel-iface: enp1s0

  # Rotate pods' logs less often, so that Alloy doesn't lose any
  kubelet-arg:
    - container-log-max-size=100Mi

  node-label:
    - coven.omelette.gay/location=gs
    - topology.kubernetes.io/zone=gs # the same as its location

  # Only at home
  node-taint:
    - coven.omelette.gay/location=gs:NoSchedule
```

Flannel and [the firewall](../roles/omelette.firewall/) both use `node-ip` and `flannel-iface`. Each node accepts traffic
from the others' `node-ip`, arriving on its own `flannel-iface`.

A node outside the home network also needs:

- `wireguard_private_key`, `wireguard_ipv4_interface` and `wireguard_ipv6_interface`, for its tunnel to janus. Its
  `node-ip` is then its tunnel address, and its `flannel-iface` is `wg0`.
- `node-external-ip`, its public address.
- the label `svccontroller.k3s.cattle.io/enablelb=true`, if it should have load balancers. Their ports are only open on
  controllers (`firewall_public_tcp_ports` and `firewall_public_udp_ports` in `group_vars/k3s_controllers`).

[strix](../coven/inventory/host_vars/strix) is an example of a node outside the home network, and
[grimhilde](../coven/inventory/host_vars/grimhilde) of one at home.

## Easy to miss

- **The zone label.** Without `topology.kubernetes.io/zone`, Longhorn creates zonal volumes with no topology, and only
  logs a warning.
- **Changing labels later.** k3s adds a new `node-label` to an existing node when it restarts, but doesn't remove one
  that's taken out of `host_vars`: use `kubectl label node <node> <label>-` for that. It only applies `node-taint` when
  the node first registers.
- **The node's SSH host key.** CI can't connect until it's in the `SSH_KNOWN_HOSTS` secret (see
  [bootstrapping](./bootstrapping.md#github-actions)).
- **The other nodes need the playbook too.** They don't accept the new node's traffic until it has run on them. A run with
  `-l my-new-server` only sets up the new node, and can't check that the nodes reach each other.

# Network policies

[ADR 017](./adr/017-deny-traffic-between-namespaces-by-default.md) covers what we allow and deny, and why.

## Rolling out a policy

Roll policies out one namespace, or a small group, at a time. After each one:

1. **Restart the namespace's workloads**, so that their connections reopen. Connections that were already open carry on,
   which hides a missing allow. Restarting Vault means unsealing it, so for Vault, restart what connects to it instead.
2. **Check the app works**, including its login and its metrics in Prometheus.
3. **Run any backups and scheduled jobs by hand**, so that a missing allow shows now and not when they're next due.

Then carry on with the next one. The operators, `longhorn-system` and `monitoring` are the exceptions, as a mistake
there affects everything else or hides other problems. Leave those overnight first, so that the nightly backups run.

If something stops connecting, see
[Connections refused by a network policy](./diagnosing-issues.md#connections-refused-by-a-network-policy).

## Writing and testing a policy

Use the chart's own policy if it has one that fits. If it doesn't, write our own, with a comment saying why. Render the
chart's first, as some also limit egress or let in the whole namespace.

Test it on the testlab from throwaway pods: one with each allowed caller's labels, one that isn't listed, and one in another
namespace with an allowed caller's label. Two things can make a working policy look broken:

- **A new pod is refused for its first few seconds**, until the policy controller has picked it up. Wait 15 seconds before
  connecting.
- **A pod that's shutting down still shows as running.** After a restart, make sure you're connecting to the new pod.

## Denying egress

Set `default_deny_egress` on a [namespace](../tfmodules/namespace/) if nothing in it ever connects out. It's all or
nothing: if anything in the namespace does, leave it off. Apps can't add policies that allow egress while it's on, so if one
starts needing to connect to something, turn it off here first.

## Removing a bad policy

The fix is normally an allow in code. If it can't wait, delete the policy (ask a human first), and revert it in code
before the next deploy puts it back:

```shell
kubectl -n <namespace> delete networkpolicy <name>
```

`login.sh` and CI both need Vault, and `login.sh` needs Keycloak too. If the policy has cut either of them off, SSH to
strix and use `sudo k3s kubectl` instead, which needs neither.

# Network policies

[ADR 017](./adr/017-deny-traffic-between-namespaces-by-default.md) covers what we allow and deny, and why.

## Rolling out a policy

Roll policies out one namespace, or a small group, at a time. After each one:

1. **Restart the namespace's workloads**, so that their connections reopen. Connections that were already open carry on,
   which hides a missing allow. Restarting Vault means unsealing it, so for Vault, restart what connects to it instead.
2. **Check the app works**, including its login, its metrics in Prometheus, and any backups and scheduled jobs.
3. **Watch the alerts for a day** before the next one.

If something stops connecting, see
[Connections refused by a network policy](./diagnosing-issues.md#connections-refused-by-a-network-policy).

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

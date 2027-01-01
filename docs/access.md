# Getting access

How to get into the cluster, the hosts and the web UIs. For the testlab, use `--local` instead of `--coven`.

## Cluster credentials

**Normally, run `./login.sh --coven`.** It logs in to Vault through Keycloak in your browser, and gets a short-lived
Kubernetes token from Vault, which it saves in the `coven` kubeconfig context for `kubectl` and `helm`. It only works
while Vault is unsealed and Keycloak is up, so if it fails, that's a clue: Vault is usually sealed (see
[`VaultIsSealed`](./diagnosing-issues.md#vaultissealed)) or Keycloak has a problem, rather than the API server being
down. If both are up but Vault rejects the login, see
[getting into Vault when Keycloak login is broken](./vault.md#getting-in-when-logging-in-with-keycloak-is-broken).

When the token expires, `kubectl` fails with `Unauthorized`. Run `login.sh` again, rather than switching to
`bootstrap-auth.sh`.

**If Vault or Keycloak is down, run `./bootstrap-auth.sh --coven`.** It SSHes to strix and copies the k3s admin client
certificate from `/etc/rancher/k3s/k3s.yaml` into your kubeconfig, so it only needs SSH access to strix. These
credentials are full cluster-admin and long-lived, so treat them as break-glass, and go back to `login.sh`, which
replaces them, once Vault is available. Using them sets off
[`K3sAdminCertificateUsed`](./diagnosing-issues.md#k3sadmincertificateused).

You can also SSH to strix and run `sudo k3s kubectl`, which needs neither Vault nor Keycloak.

**If you're an AI agent:**

- Don't run `login.sh`. It opens a browser for a human to sign in to Keycloak, and hangs until they have.
- Check whether credentials are already in place with `kubectl config current-context` (it should be `coven`) and
  `kubectl auth can-i get pods -A`. If they aren't, or commands start failing with `Unauthorized`, ask a human to run
  `./login.sh --coven`, then carry on.
- `bootstrap-auth.sh` isn't interactive, but it gives break-glass credentials, so check with a human before running it.

## Reaching the hosts

Users in the `ssh_users` group var can SSH to the hosts and have passwordless sudo.

grimhilde has no public address, so how you reach it depends on where you are:

| From                      | strix                                   | grimhilde                                                       |
|---------------------------|-----------------------------------------|-----------------------------------------------------------------|
| The home network (where we normally work from) | `strix.xdc.omelette.gay` over the internet | Directly on the LAN at 192.168.178.36 (`grimhilde.gs.omelette.gay`) |
| GitHub Actions            | Over the internet                       | Through a WireGuard tunnel to janus, which the workflow brings up |
| Anywhere else             | Over the internet                       | Not directly reachable; jump through strix, which is on the home LAN via its own tunnel |

The Ansible job (in [.github/workflows/configure-hosts.yml](../.github/workflows/configure-hosts.yml)) brings up its own
WireGuard peer (192.168.178.204) to janus before running the playbook, so it can reach grimhilde, and takes it down
again afterwards. A concurrency group stops two runs using the peer at once. If that tunnel can't be established (for
example because janus or the home internet connection is down), it will fail. The Terraform jobs
only talk to the Kubernetes API on strix, Vault and cloud APIs, so they don't need the tunnel.

From anywhere else, use `ssh -J strix.xdc.omelette.gay 192.168.178.36` to reach grimhilde. It only works while strix's
WireGuard tunnel is up.

### Giving someone SSH access

There is a group var called `ssh_users` which consists of usernames and SSH keys which can sudo. You can configure this group var
to add a new user and the SSH keys that user can connect from. An existing SSH user will first need to run the
Ansible playbook to then add your account to it!

## Port-forwards

None of these are exposed to the internet. Each command blocks while the forward is open.

```shell
# Prometheus - http://localhost:9090
kubectl -n monitoring port-forward svc/kube-prometheus-kube-prome-prometheus 9090:9090

# Alertmanager - http://localhost:9093
kubectl -n monitoring port-forward svc/kube-prometheus-kube-prome-alertmanager 9093:9093

# Loki - http://localhost:3100
kubectl -n monitoring port-forward svc/loki-gateway 3100:80

# Traefik dashboard - http://localhost:8080/dashboard/
kubectl -n kube-system port-forward deployments/traefik 8080:8080

# Longhorn UI - http://localhost:8000/
kubectl -n longhorn-system port-forward svc/longhorn-frontend 8000:80
```

The Traefik dashboard is enabled in "insecure" mode. Its port isn't published, and a NetworkPolicy refuses connections to
it from other pods, so a port-forward is the only way in.

## Web UIs

- **Grafana**: https://monitoring.coven.omelette.gay, SSO-only (the login form is disabled).
- **Vault**: https://vault.coven.omelette.gay (see [logging in to the UI](./vault.md#logging-in-to-the-ui)).
- **GlitchTip**: https://errors.omelette.gay.

Prometheus, Alertmanager, Loki, the Traefik dashboard and the Longhorn UI need a port-forward.

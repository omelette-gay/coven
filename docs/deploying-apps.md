# Deploying apps

We want to let apps deploy to this repo in addition to the 3rd party ones that are deployed within this repo. Rather than
define it in this repo, and have to run an entire cluster upgrade to do it, we generally want each app to deploy itself
from its own code and own GitHub Actions on a continuous delivery model.

Vault in the cluster can be configured to trust GitHub tokens for particular repos, and grant access to deploy into a
namespace from that repo. We have a GitHub Action ([vault-k8s-login-action](https://github.com/omelette-gay/vault-k8s-login-action/))
that simplifies logging into the cluster with the GitHub token and obtaining k8s credentials. For an example of this,
have a look at the [deployment action for Chris's Weight Tracker](https://github.com/cnorthwood/chriss-weight-tracker/blob/main/.github/workflows/deploy.yml), which
uses this action, writes out a kubeconfig, and then uses Helm to install to the namespace.

Sometimes the apps we deploy will need some other secrets from the cluster. To simplify the process, this repo can also
sync secrets from Vault into the namespace, sync the global GitHub Container Registry secret (which allows pulling from
private repos that Chris has access to), and create a Keycloak client with its credentials written into k8s.

## Adding an app

Each app has a file in [coven/apps/](../coven/apps/) that composes the modules it needs. Copy a similar app's file, such as
[home-assistant.tf](../coven/apps/home-assistant.tf) (which uses most of them) or
[moretobooks.tf](../coven/apps/moretobooks.tf) (the smallest). The modules are in [tfmodules/](../tfmodules/):

| Module | Use it for |
|---|---|
| [namespace](../tfmodules/namespace/) | The namespace. One per namespace |
| [ghcr-credentials](../tfmodules/ghcr-credentials/) | The GHCR pull secret, if the app uses private images. One per namespace |
| [github-deployment-role](../tfmodules/github-deployment-role/) | Letting a GitHub repo deploy to the namespace. One per repo, so several repos can share a namespace |
| [home-network-address](../tfmodules/home-network-address/) | An address on the home network for one of the app's pods, if it has to find or reach devices at home. Needs `allowed_networks` on the namespace |
| [vault-k8s-secret](../tfmodules/vault-k8s-secret/) | Syncing a Vault secret into the namespace as a Kubernetes Secret. One per secret |
| [keycloak-client](../tfmodules/keycloak-client/) | A Keycloak client for the app to authenticate users with. Read [single sign-on](./sso.md) first |
| [backup-credentials](../tfmodules/backup-credentials/) | Credentials for backing the app's database up to its own folder in the backup bucket, synced into the namespace (no separate `vault-k8s-secret` needed). See [backups and recovery](./backups-and-recovery.md#who-can-reach-which-backups) |
| [postgres-restore-test](../tfmodules/postgres-restore-test/) | A weekly test that the app's PostgreSQL backups can be restored. Add one for any CNPG database that's backed up, with `test_restore = true` on its `backup-credentials` |
| [mariadb-restore-test](../tfmodules/mariadb-restore-test/) | A weekly test that the app's MariaDB backups can be restored. Add one for any MariaDB that's backed up, with `test_restore = true` on its `backup-credentials` |
| [volume-restore-test](../tfmodules/volume-restore-test/) | A monthly test that a volume's Longhorn backup can be restored. Add one for every volume the app labels for backup |

```hcl
module "example_namespace" {
  source = "../../tfmodules/namespace"

  name              = "example-app"
  allowed_hostnames = ["example.omelette.gay"]    # every hostname the app can serve: any others are refused
  allowed_networks  = []                          # optional: extra networks its pods can use: any others are refused
  pod_security      = "baseline"                  # optional: baseline (the default) or restricted
}

module "example_ghcr_credentials" {              # optional: creates the ghcr-credentials Secret, for imagePullSecrets
  source = "../../tfmodules/ghcr-credentials"

  namespace = module.example_namespace.name
}

module "example_deployment" {
  source = "../../tfmodules/github-deployment-role"

  github_repo   = "omelette-gay/example-app"      # the GitHub repo that's allowed to deploy
  role_name     = "example-app"                   # the action logs in as github-example-app (see below)
  k8s_namespace = module.example_namespace.name   # the repo gets the admin role in this namespace
}

module "example_secret" {                        # optional, once per secret
  source = "../../tfmodules/vault-k8s-secret"

  vault_secret_name        = "example-app/config" # the secret in Vault, which you create yourself
  k8s_secret_name          = "example-app-secrets"
  k8s_namespace            = module.example_namespace.name
  k8s_service_account_name = "example-app-secrets"
  vault_role_name          = "example-app-secrets"
}

module "example_sso" {                            # optional
  source = "../../tfmodules/keycloak-client"

  keycloak_url        = local.keycloak_url
  keycloak_realm      = local.keycloak_realm
  client_id           = "example-app"
  client_name         = "Example"
  valid_redirect_uris = ["https://example.omelette.gay/oidc/callback/"]
  client_roles        = ["admin"]                 # optional: grant them to groups in sso-groups.tf
  k8s_namespace       = module.example_namespace.name
  k8s_secret_name     = "sso-secrets"
}
```

The values in Vault aren't in the repo: write them with the Vault UI or CLI before the app uses them.

The namespace's [Pod Security](./cluster-overview.md#pod-security) level is `baseline` unless `pod_security` sets it to
`restricted`, so pods that are privileged, use host networking or mount host paths are refused. Nothing above
`baseline` is available to self-deploying apps, and an app can't change the level itself, because its deploy role can't
edit its `Namespace`. If its pods need to be on the home network, for example to find devices there, give them an
[address on it](../tfmodules/home-network-address/) instead of host networking.

The Keycloak client's Secret has the same keys for every app: `client_id`, `client_secret`, `authorization_endpoint`,
`token_endpoint`, `userinfo_endpoint` and `jwks_endpoint` (see the [module](../tfmodules/keycloak-client/)). The client's
roles are passed through as the `roles` claim when logging in, and the app is responsible for reacting appropriately to
them. Grant roles to groups in `coven/apps/sso-groups.tf` using the module's `role_ids` output; who's in each group is
managed in the Keycloak UI. Any user in the realm can log in to any client, so read [single sign-on](./sso.md) before adding a Keycloak
client to an app.

Like every other change, it's applied when it's merged to `main` (see the [cluster overview](./cluster-overview.md)).

## What the app's repo needs

- **A default branch called `main`.** Vault only lets workflows running on `main` log in, so other branches, tags and
  pull requests can't deploy. Any workflow on `main` can, whatever its file is called.
- **A deploy workflow** that runs on pushes to `main`. Its deploy job needs the `id-token: write` permission, and these
  inputs of [vault-k8s-login-action](https://github.com/omelette-gay/vault-k8s-login-action/): `vault-github-role` and
  `vault-k8s-role` set to `github-<role_name>` (`github-example-app` above), and `vault-k8s-namespace` set to the
  namespace.
- **No `pull_request_target` workflows that run a pull request's code.** They run as `main`, even for a pull request
  from a fork, so they could let anyone deploy.

Anyone who can push to `main` can deploy, including Renovate, so only give write access to people who should be able to.

## What a deploy can manage

An app's deploy gets Kubernetes's built-in
[`admin` role](https://kubernetes.io/docs/reference/access-authn-authz/rbac/#user-facing-roles) in its own namespace. It
covers the standard resources, but not the `Namespace` itself, resource quotas or anything cluster-scoped, such as
CRDs. It only covers an operator's custom resources if a ClusterRole labelled
`rbac.authorization.k8s.io/aggregate-to-admin: "true"` adds them:

| Custom resources | Added by |
|---|---|
| cert-manager, External Secrets, MariaDB | Their charts, by default. For External Secrets, only `ExternalSecret` and `PushSecret` can be changed: get a `SecretStore` from [vault-k8s-secret](../tfmodules/vault-k8s-secret/) or [ghcr-credentials](../tfmodules/ghcr-credentials/) |
| CloudNativePG | `rbac.aggregateClusterRoles` in [cnpg](../tfmodules/cnpg/) |
| CloudNativePG backups (`ObjectStore`) | A ClusterRole in [cnpg](../tfmodules/cnpg/) |
| Prometheus Operator | `global.rbac.createAggregateClusterRoles` in [kube-prometheus-stack](../tfmodules/kube-prometheus-stack/) |
| Traefik (`IngressRoute`, `Middleware`, `ServersTransport`) | A ClusterRole in [stack-bootstrap](../tfmodules/stack-bootstrap/traefik.tf) |

If a deploy fails with `forbidden` on a custom resource, its operator is missing from this list. When an app starts
using a new operator, turn on the chart's option for aggregated roles if it has one, and otherwise add a ClusterRole with
that label next to the operator, listing only the resources apps need.

Some resources are refused, or ignored, because they could affect other namespaces:

- **MariaDB**: `mariaDbRef` and `maxScaleRef` can only point at the app's own namespace.
- **Traefik**: `forwardAuth` middlewares are refused, and so are `IngressRoute`s to Traefik's internal services, apart
  from `noop@internal`.
- **Monitoring**: use `ServiceMonitor`, `PodMonitor`, `Probe` and `PrometheusRule`. Monitors can't use files, such as
  `bearerTokenFile`: use a Secret instead. Every other kind, such as `ScrapeConfig` and `AlertmanagerConfig`, is ignored
  without an error.
- **NetworkPolicies**: the app can add its own, but can't change `default-deny-ingress`, `default-deny-egress`,
  `allow-same-namespace` or `allow-acme-challenges`, or use those names. It can't allow egress if its namespace has
  `default_deny_egress`.

[admission-policies](../tfmodules/admission-policies/) has the policies that refuse these.

## Hostnames

An app can only serve the hostnames in its `allowed_hostnames` list, in its file in `coven/apps/`. The list is empty by
default, so a new app can't serve anything until it has one. [Admission policies](../tfmodules/admission-policies/)
refuse anything else when the app deploys, and the error says which rule it broke:

- **`Ingress`**: every rule needs a `host` from the list, and so does everything in `tls.hosts`. `defaultBackend` isn't
  allowed.
- **`IngressRoute`**: every route's `match` has to start with ``Host(`...`)``, with a hostname from the list, and can
  only add other matchers with `&&`. Use backticks, and a route for each host instead of `||`.
- **external-dns annotations**: only `external-dns.kubernetes.io/hostname`, with hostnames from the list. Most apps
  don't need it, as external-dns uses the hosts in the `Ingress`.
- **Certificates**: get them from cert-manager's `ClusterIssuer`s, for hostnames from the list or the app's own Services.
  An `Issuer` is refused, and so is a Secret with a `tls.crt` from anything else, including External Secrets.

To give an app another hostname, add it to the list and merge that before deploying the app with it. To take one away,
remove it from the app first: the policies only check changes, so taking it off the list leaves existing routes
working.

The list is for the namespace, so repos that share one, such as `pling-org-uk`'s, can all serve its hostnames.

## Letting traffic in

A new app's namespace refuses traffic from other namespaces, including Traefik and Prometheus, unless a NetworkPolicy
allows it (see [network policies](./network-policies.md)). Put the allows in the app's own chart, next to the ports and
labels they use. For a website:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-traefik
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: example
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              app.kubernetes.io/name: traefik
      ports:
        - port: 8080 # the pod's port, not the Service's
```

For metrics, allow `monitoring` and `app.kubernetes.io/name: prometheus` in the same way. Pods in the same namespace can
already reach each other, and Let's Encrypt's challenges work without an allow.

If nothing in the namespace ever connects out, as with a static site, set `default_deny_egress = true` on it too. The app
can't then add a policy that allows egress.

Apps with `default_deny_ingress = false` in their file in `coven/apps/` don't have this yet.

## Publishing a port

Websites don't need this, as they go through Traefik. For anything else, such as a game server, use a `LoadBalancer`
Service. First, in this repo:

1. Add the port to `allowed_ports` in the app's file in `coven/apps/`, such as `["25565/TCP"]`. An
   [admission policy](../tfmodules/admission-policies/) refuses any other port, and all `NodePort` Services and `externalIPs`.
2. [Open it in the firewall](../roles/omelette.firewall/README.md#opening-a-port).

Merge both before deploying the app with it.

## Reaching the home network

Pods can't connect to anything on the home network, such as janus or a smart plug. The only way for an app to is its own
address there, from [home-network-address](../tfmodules/home-network-address/), whose README covers what to add in this
repo and in the app. The app has to run on grimhilde. Don't use host networking or add a firewall exception instead (see
[ADR 019](./adr/019-filter-traffic-to-the-nodes-with-our-own-nftables-table.md)).

## Labelling an app

Label every pod the app runs, and give each of its `Probe`s a `part_of` label, with the app's name:

```yaml
metadata:
  labels:
    app.kubernetes.io/part-of: example
---
kind: Probe
spec:
  targets:
    staticConfig:
      static: [https://example.omelette.gay/]
      labels:
        part_of: example
```

[`app.kubernetes.io/part-of`](https://kubernetes.io/docs/concepts/overview/working-with-objects/common-labels/) is the
standard label for the app a resource belongs to, including its database, object store and cache. Where the app has
its own namespace, use the namespace's name: alerts without a `part_of` use their namespace instead, so the two then
agree. Put the label on the database's pods too where the chart allows it (the CNPG `cluster` chart doesn't yet).

Alerts carry it as `part_of`, from the `Probe`'s label, and otherwise their namespace. The
[`database-down` chain](./alerting.md#inhibited-alerts) uses it to hold back an app's probe failures while its
database is down. Database alerts only have their namespace, so in a namespace that holds several apps, such as
`pling-org-uk`, they hold nothing back, as long as each app's `Probe` has its own `part_of`. kube-state-metrics
exposes the pods' label as `label_app_kubernetes_io_part_of` on `kube_pod_labels`.

## Resource requests

Set CPU and memory requests on every container the app deploys and, if it defines one, its database cluster (the
CNPG `cluster` chart's `cluster.resources`). Nothing in this repo sets defaults for the app's namespace, so a
container without requests looks free to the scheduler and can end up on a node that's already full. Size them the
same way as everything else on the cluster: from the container's p95 usage in Prometheus, with no CPU limit and
normally no memory limit. See [resource requests](./resource-requests.md) for the method and the
queries, and check the node the app runs on has room before raising them.

## PostgreSQL databases

Apps that need PostgreSQL install their own CloudNativePG cluster with the
[`cluster` chart](https://github.com/cloudnative-pg/charts/tree/main/charts/cluster), usually as a subchart. Take the
image from the shared `postgresql` ClusterImageCatalog (see [ADR 009](./adr/009-take-postgres-images-from-a-shared-image-catalog.md))
rather than setting an image, and set only the major version:

```yaml
version:
  postgresql: "18"
cluster:
  imageCatalogRef:
    kind: ClusterImageCatalog
    name: postgresql
```

The catalog is updated weekly through this repo's Renovate pull requests, and the operator then rolls the database to
the new image on its own, with a switchover. Apps don't need any extra permissions to use it.

- Use the newest major in the catalog for a new database. Older majors drop out of the catalog after they're end of
  life, and a cluster whose major isn't in the catalog stops being reconciled.
- Changing `version.postgresql` to a newer major upgrades the database in place when the app next deploys. Test it on a
  copy first, and make sure a recent backup exists.
- The chart truncates `version.postgresql` to the major, so `"18.4"` still means the latest 18.x in the catalog. If you
  really need a specific minor version, set a digest-pinned `cluster.imageName` instead, but then nothing updates it.
- Every database here uses `C` collation, the chart's default. Keep it: the catalog's minimal images have no other
  locales.

## Apps defined in this repo

Some apps, such as Outline and Vikunja, are deployed by Terraform from a module of their own, called from `coven/apps/`.
Build a new one from the shared modules, and copy [outline](../tfmodules/outline/) for how they fit together:

| Module | Use it for | Watch out for |
|---|---|---|
| [postgres-cluster](../tfmodules/postgres-cluster/) | A PostgreSQL database, with its alerts, backups and restore tests | Stagger its backup and restore test schedules from the other databases' |
| [object-store](../tfmodules/object-store/) | S3-compatible storage | Set `longhorn_recurring_job_name` when it's first created. Changing it later moves RustFS to a new, empty volume |
| [valkey](../tfmodules/valkey/) | A cache, or a session store | The app's pods need `client_pod_labels`, or Valkey refuses them. It's never backed up |
| [generated-secret](../tfmodules/generated-secret/) | A secret nobody needs to know | It won't take over a Secret that already exists |
| [keycloak-client](../tfmodules/keycloak-client/) | Logging in with Keycloak | Read [single sign-on](./sso.md) first |
| [traefik-block-path](../tfmodules/traefik-block-path/) | Hiding metrics from the web | |
| [volume-restore-test](../tfmodules/volume-restore-test/) | Testing the backup of any other volume | Each test needs its own night, no later than the 28th |

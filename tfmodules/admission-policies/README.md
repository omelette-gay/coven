# Admission policies

ValidatingAdmissionPolicies that limit what can be deployed to a namespace. They apply to every namespace, apart from any
exceptions below. Called by the bootstrap stack. Each area has its own file, and [main.tf](./main.tf) creates the
policies. Multus's policy is in [its own module](../multus/), as it's only needed with Multus.

They check changes, not what's already there.

## Hostnames

A namespace can only serve the hostnames in its `omelette.gay/allowed-hostnames` annotation, separated by commas. One
with no list can't serve any. Terraform sets it where it creates the namespace: each service's module fills it in from
its own hostname, and self-deploying apps' come from `allowed_hostnames` in [namespace](../namespace/). Apps can't edit
their own `Namespace`, so they can't change it.

| Policy | What it checks |
|---|---|
| `hostnames-ingress` | Every rule in an `Ingress` has a host on the list, and every TLS host is on it too. Default backends are refused |
| `hostnames-ingressroute` | Every route in an `IngressRoute` starts with a ``Host(`...`)`` on the list, and only adds matchers with `&&` |
| `hostnames-external-dns` | external-dns's `hostname` annotation, on an `Ingress` or a `Service`, only has names on the list. Its other annotations are refused |

cert-manager's temporary Ingresses for Let's Encrypt's HTTP-01 challenges are in the same namespace as the certificate,
so they're checked too.

Taking a hostname off a list doesn't remove the routes that use it. The policies cover the kinds of route we use. Before
letting apps create another kind, such as `IngressRouteTCP` or the Gateway API's routes, add a policy for it.

## Certificates

Certificates follow the same list, so that an app can't make one for another service's hostname:

| Policy | What it checks |
|---|---|
| `certificates-names` | Every name on a cert-manager `Certificate` is on the list, is one of the namespace's own Services, or has no dots in it |
| `certificates-databases` | The same, for the extra names a PostgreSQL or MariaDB database can add to its certificate, and for a `DatabaseRole` with a client certificate. Databases and their extra Services can't have dots in their own names |
| `certificates-requests` | Only cert-manager creates `CertificateRequest`s, and apps can't create an `Issuer`. It doesn't apply to cert-manager's own namespace |
| `certificates-secrets` | Only cert-manager and the PostgreSQL and MariaDB operators write a Secret's `tls.crt`. It doesn't apply to the namespaces of components that make their own |

Terraform and admins can still write any `CertificateRequest`, `Issuer` or Secret. Before adding another operator that makes
certificates in apps' namespaces, add its service account to `certificates-secrets`, and check what names it lets an app
add.

## Ports

A namespace can only publish the ports in its `omelette.gay/allowed-ports` annotation, such as `80/TCP,443/TCP`. It's set
in the same way: the game servers' modules fill it in from their own port, and self-deploying apps' come from
`allowed_ports`. `service-ports` checks every `Service`:

- **`LoadBalancer`** Services can only use ports on the list. k3s opens these on the node itself.
- **`NodePort`** Services are refused. `LoadBalancer` Services still get NodePorts automatically, and Traefik needs its
  ones, but [the firewall](../../roles/omelette.firewall/) refuses them from outside.
- **`externalIPs`** are refused.

Taking a port off a list doesn't close it. The port also has to be
[open in the firewall](../../roles/omelette.firewall/README.md#opening-a-port).

## Other namespaces

These stop what's deployed in one namespace from affecting others:

| Policy | What it refuses |
|---|---|
| `mariadb-references` | MariaDB resources that point at a database in another namespace |
| `traefik-forward-auth` | `forwardAuth` middlewares |
| `traefik-internal-services` | `IngressRoute`s that use Traefik's internal services, such as its dashboard, apart from `noop@internal` |
| `traefik-middleware-services` | `errors` and `tap` middlewares that use Traefik's internal services |
| `default-network-policies` | Changing or deleting the NetworkPolicies the [namespace](../namespace/) module creates, except by someone who can delete the namespace |

## Egress

Where Terraform sets `omelette.gay/deny-egress` on a namespace, from `default_deny_egress` in [namespace](../namespace/),
`network-policies-egress` refuses any NetworkPolicy with an egress rule. Policies only add access, so an app could
otherwise undo the deny by adding one. Before turning it on for an existing app, check that it doesn't have one already.

The limits on monitoring resources are settings in [kube-prometheus-stack](../kube-prometheus-stack/). They don't stop an
app's monitors and rules from setting another namespace's labels on its metrics and alerts. We accept that, as preventing
it would mean changing how Prometheus labels everything.

# Hostname policies

ValidatingAdmissionPolicies that only let a namespace serve the hostnames it's been given. They apply to every
namespace, so one with no list can't serve any. Called by the bootstrap stack.

The list is the `omelette.gay/allowed-hostnames` annotation on the `Namespace`, separated by commas. Terraform sets it
where it creates the namespace: each service's module fills it in from its own hostname, and self-deploying apps' come
from `allowed_hostnames` in [app-namespace](../app-namespace/). Apps can't edit their own `Namespace`, so they can't
change it.

| Policy | What it checks |
|---|---|
| `hostnames-ingress` | Every rule in an `Ingress` has a host on the list, and every TLS host is on it too. Default backends are refused |
| `hostnames-ingressroute` | Every route in an `IngressRoute` starts with a ``Host(`...`)`` on the list, and only adds matchers with `&&` |
| `hostnames-external-dns` | external-dns's `hostname` annotation, on an `Ingress` or a `Service`, only has names on the list. Its other annotations are refused |

cert-manager's temporary Ingresses for Let's Encrypt's HTTP-01 challenges are in the same namespace as the certificate,
so they're checked too.

The policies check changes, not what's already there: taking a hostname off a list doesn't remove the routes that use
it. They cover the kinds of route we use. Before letting apps create another kind, such as `IngressRouteTCP` or
the Gateway API's routes, add a policy for it.

# Namespace

Creates a namespace, with its Pod Security level and what it's allowed to serve. Every namespace this repo creates uses
it, for its own services and for self-deploying apps (see [deploying apps](../../docs/deploying-apps.md)).

Several repos can deploy into one namespace, so the namespace is separate from [github-deployment-role](../github-deployment-role/),
which is per repo.

`allowed_hostnames` lists every hostname the app can serve, and [admission-policies](../admission-policies/) refuses any
others. It's empty by default, so the app can't serve anything until it's set.

`allowed_ports` lists the ports its `LoadBalancer` Services can use, such as `25565/TCP`. It's empty by default, and most
apps don't need any, as websites go through Traefik.

`allowed_networks` lists the extra networks its pods can join, such as an address on the home network, and
[multus](../multus/) refuses any others. It's empty by default too.

`pod_security` sets the namespace's Pod Security level: `baseline` by default, `restricted`, or `privileged` for
services that need it. Apps can't change it themselves, as they can't edit their `Namespace`.

`default_deny_ingress` refuses traffic from other namespaces, unless a policy allows it (see
[network policies](../../docs/network-policies.md)). It's on by default. Namespaces that set it to `false` don't have
their allows yet: put those next to the workload, and deploy them before turning it on. With it on, pods in the same
namespace can still reach each other unless `allow_same_namespace` is `false`, and Traefik can reach the pods
cert-manager answers Let's Encrypt's challenges with.

`default_deny_egress` stops the namespace's pods connecting to anything, including DNS. They can still answer requests, and
[admission-policies](../admission-policies/) refuses any policy from the app that would allow egress. It's off by default,
and only for namespaces where nothing connects out, such as static sites. If anything in the namespace does, leave it off.

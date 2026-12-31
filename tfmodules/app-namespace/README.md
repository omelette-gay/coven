# App namespace

Creates the namespace for a self-deploying app (see [deploying apps](../../docs/deploying-apps.md)) and, if
`ghcr_secret_name` is set, syncs the shared GitHub Container Registry credentials from Vault into it so the app can pull
private images.

Several repos can deploy into one namespace, so the namespace is separate from [github-deployment-role](../github-deployment-role/),
which is per repo.

`allowed_hostnames` lists every hostname the app can serve, and [hostname-policies](../hostname-policies/) refuses any
others. It's empty by default, so the app can't serve anything until it's set.

`allowed_ports` lists the ports its `LoadBalancer` Services can use, such as `25565/TCP`. It's empty by default, and most
apps don't need any, as websites go through Traefik.

`allowed_networks` lists the extra networks its pods can join, such as an address on the home network, and
[multus](../multus/) refuses any others. It's empty by default too.

`pod_security` sets the namespace's Pod Security level: `baseline` by default, or `restricted`. Apps can't change it
themselves, as they can't edit their `Namespace`.

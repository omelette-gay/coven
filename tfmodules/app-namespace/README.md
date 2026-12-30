# App namespace

Creates the namespace for a self-deploying app (see [deploying apps](../../docs/deploying-apps.md)) and, if
`ghcr_secret_name` is set, syncs the shared GitHub Container Registry credentials from Vault into it so the app can pull
private images.

Several repos can deploy into one namespace, so the namespace is separate from [github-deployment-role](../github-deployment-role/),
which is per repo.

`allowed_hostnames` lists every hostname the app can serve, and [hostname-policies](../hostname-policies/) refuses any
others. It's empty by default, so the app can't serve anything until it's set.

`allowed_networks` lists the extra networks its pods can join, such as an address on the home network, and
[multus](../multus/) refuses any others. It's empty by default too.

`pod_security` sets the namespace's Pod Security level, `baseline` by default. An app whose pods need host networking
gets `host-network`, which allows that and nothing else (see [pod-security](../pod-security/)). Apps can't change it
themselves, as they can't edit their `Namespace`.

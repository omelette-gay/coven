# GitHub deployment role

Lets a GitHub repo deploy to a namespace, for a self-deploying app (see [deploying apps](../../docs/deploying-apps.md)).
The repo's GitHub Actions log in to Vault with their OIDC token, using
[vault-k8s-login-action](https://github.com/omelette-gay/vault-k8s-login-action/) with `vault-github-role` and
`vault-k8s-role` set to `github-<role_name>` and `vault-k8s-namespace` to the namespace, and get short-lived credentials
with Kubernetes's built-in `admin` role, only in that namespace. See [what a deploy can
manage](../../docs/deploying-apps.md#what-a-deploy-can-manage) for what that covers.

Only workflows running on the repo's `main` branch can log in: other branches, tags and pull requests are refused. See
[what the app's repo needs](../../docs/deploying-apps.md#what-the-apps-repo-needs).

The namespace comes from [namespace](../namespace/), and secrets and SSO from
[vault-k8s-secret](../vault-k8s-secret/) and [keycloak-client](../keycloak-client/). Several repos can share a namespace,
so call this module once per repo.

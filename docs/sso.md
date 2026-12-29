# Single sign-on with Keycloak

Keycloak (https://auth.coven.omelette.gay) is our identity provider. This guide explains how apps use it, what
controls who can do what in each app today, and what to check when putting a new app behind SSO. Read it before adding
or changing a Keycloak client, or before giving someone new an account.

## How it works

### Realms, users and groups

- The `master` realm is only for administering Keycloak itself.
- The `omelette.gay` realm holds everyone who logs in to our apps.
- The `admins` group in `omelette.gay` is for Chris and Meg. It's given the admin role in Vault, Grafana and Home
  Assistant, and Vault admin can read every secret and issue cluster-admin Kubernetes credentials. Treat membership of
  `admins` as full control of everything.
- Anyone else (for example friends using a tool we host) should be in a group that describes them, such as `friends`,
  and never in `admins`.
- **Groups and the roles they hold are in code; who's in each group is not.** Every group and its full list of roles
  is in `coven/apps/sso-groups.tf`, and a role granted to a group in the Keycloak UI is removed on the next apply.
  Add people to groups in the Keycloak UI (see [ADR 007](./adr/007-manage-keycloak-group-roles-in-code-and-membership-in-the-ui.md)).
  Only `admins` exists today.

### Clients, roles and tokens

Each app has its own **client** in the `omelette.gay` realm. A client can have **client roles**, which are granted to
users or groups. Each client has a protocol mapper that puts that client's roles into the token, usually in a claim
called `roles`.

The mapper only includes roles from its own client, so one app's roles never appear in another app's token. This matters
because role names are reused: Home Assistant has an `admin` role, and another app could too. Vault also checks the
token's audience, so a token issued to another client can't be used to log in to Vault.

### Keycloak authenticates, the app authorises

**Any enabled user in the `omelette.gay` realm can log in to any client.** Keycloak has no setting that limits a client
to particular users or groups, so it doesn't stop someone logging in to an app they've been given no roles in. It only
confirms who they are and passes their roles to the app. Whether they can then do anything is decided entirely by the
app.

An app can treat a user with none of its roles in one of three ways:

1. **It refuses the login.** The app requires a role and turns away anyone without it.
2. **It lets them in with no access.** The app creates an account, but it can't see or change anything until someone
   grants access inside the app.
3. **It lets them in with useful access.** The app creates an account that can already use it, or can create things of
   its own.

The first two are safe to give someone a Keycloak account for. The third means everyone in the realm can use that app.
That can be acceptable, but it should be a deliberate choice.

## Current apps

| App | Client defined in | Gated by | A user with no roles gets |
|---|---|---|---|
| Vault | `tfmodules/stack-platform/vault.tf` | Vault's OIDC role only accepts tokens with its admin role (`bound_claims`) and audience (`bound_audiences`) | Login refused (1) |
| Grafana | `tfmodules/stack-platform/monitoring.tf` (via `tfmodules/keycloak-client`); gate in `tfmodules/kube-prometheus-stack/values/grafana.yaml.tftpl` | `role_attribute_path` only gives a role to admins, and `role_attribute_strict` refuses anyone else | Login refused (1) |
| Home Assistant | `coven/apps/home-assistant.tf`; gate in the `omelette-gay/home-assistant` chart | `auth_oidc` `roles.user` is `resident` and `roles.admin` is `admin`, so users need one of them | Login refused (1) |
| Wedding | `coven/apps/wedding.tf`; gate in `omelette-gay/wedding` | Django admin requires `is_staff`, which SSO-created users don't have. RSVPs use invite codes, not login | An account that can't see anything (2) |
| GlitchTip | `tfmodules/glitchtip` (via `tfmodules/keycloak-client`) | Everything is inside organizations. New users belong to none, and only superusers can create them (`ENABLE_ORGANIZATION_CREATION` defaults to false) | An account that can't see anything until invited to an organization (2) |
| Vikunja | `tfmodules/vikunja` (via `tfmodules/keycloak-client`) | Nothing: Vikunja's OpenID login can't require a role or group claim | Their own empty account, which can create projects but sees nobody else's unless they're shared with it (3). Accepted |
| Grist | `tfmodules/grist` (via `tfmodules/keycloak-client`) | Nothing: Grist's OIDC login can't require a role or group claim | A personal site, and they can create team sites, but they see nobody else's documents unless they're shared with them (3). Accepted |
| Outline | `tfmodules/outline` (via `tfmodules/keycloak-client`) | Nothing: Outline's OIDC login can't require a role or group claim, and it has no setting to require an invite | A Viewer in the workspace, the default role for new members (set by hand), who can read every collection open to the workspace but not private ones (3). Accepted |
| Vikunja MCP (claude.ai) | `tfmodules/vikunja` (via `tfmodules/keycloak-client`) | Nothing in Keycloak. The gateway refuses tokens without a `vikunja_mcp_token` claim, and Vikunja checks the token's own permissions | Login works, but every MCP request is refused until they set a Vikunja token on their account page (1) |

Things to know about these:

- **Home Assistant has no per-device permissions for non-admin users.** The `resident` role can control everything in
  the house, including locks and heating. Only give it to people who live there.
- **Any realm user can use Vikunja.** It has no setting to require a role or group claim (checked at v2.8.0), so
  everyone in `omelette.gay` gets an account. That account only sees projects it creates or that are shared with it,
  so it can't see Chris and Meg's tasks. Accounts are linked to Keycloak by issuer and `sub`, not email.
- **Any realm user can use Grist, and Grist matches accounts by email.** It only accepts a verified email, and Keycloak
  marks an email unverified when it changes, so nobody can take over an account by switching to its address. Someone
  who changes their own email gets a new, empty Grist account. Grist's MCP server is behind Grist's own OAuth server,
  not a Keycloak client. See [tfmodules/grist](../tfmodules/grist/README.md).
- **Any realm user can log in to Outline and read the workspace.** They join as Viewers, the default role for new
  members, which is set in Outline's settings rather than in code. Viewers can read every collection open to the
  workspace, so keep anything only for us in private collections. Outline matches accounts by `sub`. Admins are set
  in Outline, not Keycloak. Its MCP server is behind Outline's own OAuth server, not a Keycloak client. See
  [tfmodules/outline](../tfmodules/outline/README.md).
- **The Vikunja MCP client puts a secret in access tokens.** Its user attribute mapper copies each person's
  `vikunja_mcp_token` attribute into the access tokens for that client only, so the gateway can send it to Vikunja.
  Never add that mapper to a shared client scope, or every app would get everyone's Vikunja token. See
  [ADR 008](./adr/008-put-an-oauth-gateway-in-front-of-vikunjas-mcp-server.md).
- **Role mappings are made by Terraform.** `coven/apps/sso-groups.tf` gives `admins` Vault's `vault-admin`, Grafana's
  `grafana-admin` and Home Assistant's `admin`, and nothing else. The platform stack also grants `vault-admin` and
  `grafana-admin`, so they work on a fresh cluster before the apps stack is applied. Nobody has Home Assistant's
  `resident` role, as nobody but Chris and Meg lives there.

### Realm settings that affect everyone

- **Default roles** (Realm settings → User registration → Default roles) are given to every user. They should only be
  `offline_access`, `uma_authorization` and the `account` client's roles. Never add `realm-management` roles or app
  roles here.
- **Self-registration** is off (`registration_allowed = false` in `tfmodules/stack-platform/keycloak.tf`).
- **Users can edit their own profile**, including their email address, through the account console. Apps shouldn't
  trust an email address to identify an existing account unless it's verified.
- **The user profile is managed by Terraform** (`tfmodules/stack-platform/keycloak-user-profile.tf`), to add the
  `vikunja_mcp_token` attribute. The resource replaces the whole profile, so it repeats Keycloak's default attributes:
  change them there, not in the admin console.

## Letting Claude use Vikunja

Claude reaches Vikunja through its MCP server at `https://tasks.omelette.gay/api/v2/mcp`, as you, through the
`vikunja-mcp` client. This is for claude.ai: the client only allows claude.ai's callback addresses, so other MCP
clients, such as Claude Code, can't log in. Vikunja's MCP server only takes Vikunja's own API tokens, so each person
keeps one in their Keycloak account, and a gateway swaps it in for their Keycloak login. This is unusual: it's the
only place we keep a secret in Keycloak rather than Vault. See
[ADR 008](./adr/008-put-an-oauth-gateway-in-front-of-vikunjas-mcp-server.md) for why.

### 1. Create a Vikunja API token

In Vikunja, open **Settings → API Tokens** and create a token:

- **Title:** something like `Claude`, so you know what it's for.
- **Expiry:** when it expires, Claude stops working until you create a new one and repeat step 2. Pick a date you'll
  remember, or no expiry.
- **Permissions:** tick **mcp → access**, and the read, create and update permissions for whatever Claude should work
  with (projects, tasks, labels, comments and so on). **Leave every delete permission unticked.** Vikunja has no
  trash or undo, and the token's permissions are the only thing stopping Claude deleting things.

Copy the token. Vikunja only shows it once.

### 2. Add it to your Keycloak account

Go to your account page (`https://auth.coven.omelette.gay/auth/realms/omelette.gay/account`), open **Personal info**,
paste the token into **Vikunja MCP token**, and save.

An admin can also set it for someone in the admin console: `omelette.gay` realm → **Users** → the user → **Details**.

### 3. Connect claude.ai

In claude.ai, go to **Settings → Connectors → Add custom connector**:

- **URL:** `https://tasks.omelette.gay/api/v2/mcp`
- **Advanced settings:** the OAuth client ID and secret, from the `vikunja-mcp-oidc` Secret. An admin can read them
  with `kubectl get secret vikunja-mcp-oidc -n vikunja -o jsonpath='{.data.client_id}' | base64 -d` (and the same
  for `client_secret`).

claude.ai sends you to Keycloak to log in, and then Claude can use Vikunja as you.

### Changing or revoking it

- **To replace the token**, paste the new one on your account page. Claude picks it up when its access token is next
  refreshed, within a few minutes.
- **To revoke Claude's access**, delete the token in Vikunja's settings. That takes effect straight away. Clearing the
  attribute in Keycloak also works, once Claude's current access token expires (5 minutes).
- If a token might have leaked, delete it in Vikunja, not just in Keycloak: it works against Vikunja's API on its
  own.

## Integrating a new app

### 1. Find out how the app handles roles

Before writing any code, read the app's SSO documentation and work out which of the [three
types](#keycloak-authenticates-the-app-authorises) it is. In particular:

- Can it require a role or group claim to log in at all?
- Does it create accounts automatically on first login? If so, what can a new account do by default? Can it create its
  own projects, organizations, boards or similar?
- How does it match an SSO login to an existing account? By the `sub` claim, username, or email?
- Does it have its own sign-up form or local accounts that need turning off?

If the app is type 3, decide whether that's acceptable for everyone in the realm before going ahead. If it isn't, see
[when a custom login flow is needed](#when-a-custom-login-flow-is-needed).

### 2. Create the client with the `keycloak-client` module

New SSO clients should use [tfmodules/keycloak-client](../tfmodules/keycloak-client/), from the app's own module,
as [tfmodules/glitchtip](../tfmodules/glitchtip/main.tf) does:

```hcl
module "keycloak_client" {
  source = "../keycloak-client"

  keycloak_url        = var.keycloak_url
  keycloak_realm      = var.keycloak_realm
  client_id           = "example"
  client_name         = "Example"
  valid_redirect_uris = ["https://${var.domain}/oidc/callback"]
  client_roles        = ["admin", "user"]
  k8s_namespace       = kubernetes_namespace_v1.this.metadata[0].name
  k8s_secret_name     = "example-oidc"

  depends_on = [kubernetes_namespace_v1.this]
}
```

The module creates:

- a confidential client with the standard (authorization code) flow,
- the client roles in `client_roles`,
- a mapper that adds this client's roles to the `roles` claim in the ID token, access token and userinfo, and
- a Kubernetes Secret with the keys `client_id`, `client_secret`, `authorization_endpoint`, `token_endpoint`,
  `userinfo_endpoint` and `jwks_endpoint`. Every client has the same keys, so point the app at whichever it needs.

It doesn't grant the roles to anyone. Grant them to groups by adding the module's `role_ids` output to the group's
`keycloak_group_roles` in `coven/apps/sso-groups.tf` (and `testlab/apps/sso-groups.tf` if the testlab runs the app):

```hcl
resource "keycloak_group_roles" "admins" {
  ...
  role_ids = [
    ...
    module.example_sso.role_ids["admin"],
  ]
  exhaustive = true
}
```

To give a role to a group that doesn't exist yet, add a `keycloak_group` and its own `keycloak_group_roles`, with
`exhaustive = true`, to `sso-groups.tf`, then add people to it in the Keycloak UI. Don't grant roles in the UI: they're
removed on the next apply. Record which group has which role in the [current apps](#current-apps) table.

Keep `valid_redirect_uris` to the exact callback URLs the app uses, not wildcards.

Self-deploying apps use the same module, from their own file in `coven/apps/` (see
[deploying apps](./deploying-apps.md)).

### 3. Configure the app

- **Require a role to log in** where the app supports it, using the `roles` claim. Prefer this over letting users in
  with no access.
- **Set access options explicitly**, even where they match the app's defaults. A default can change in an upgrade
  merged by Renovate. For example, GlitchTip only stops users creating organizations because
  `ENABLE_ORGANIZATION_CREATION` defaults to false.
- **Turn off the app's own sign-up and local logins**, so SSO is the only way in.
- **Don't link logins to existing accounts by email** unless the app checks the `email_verified` claim. Users can
  change their own email in Keycloak. Match on `sub` where possible.
- **Block metrics endpoints** at Traefik if the app serves them on its public host, as Vault, GlitchTip, Vikunja and
  Home Assistant do (see [hiding paths from the web](./https.md#hiding-paths-from-the-web)).

### 4. Check what a user with no roles gets

In the Keycloak admin console, **Clients → (the client) → Client scopes → Evaluate** shows the token a given user would
receive for that client, without logging in as them. Use it to check the roles claim contains what you expect for an
admin and for a user with no roles.

Then add the app to the [current apps](#current-apps) table, including what a user with no roles gets.

### When a custom login flow is needed

Keycloak can refuse a login before it reaches the app, using a custom authentication flow (a "Condition - user role"
step followed by "Deny access") bound to particular clients. This gives the same effect as requiring assignment to an
app in other identity providers.

It's worth building if a new app:

- can't check roles or groups itself, or
- gives users useful access by default and can't be configured not to, or
- controls something where a mistake would be serious enough to want a second check, even though the app checks roles
  too. Home Assistant is the strongest candidate today.

Every app so far either checks roles itself or is accepted as open, so we haven't built one. If we do, it's a new
feature: build it in the testlab first, manage it with Terraform, and record the decision in an
[ADR](./adr/README.md).

## Known gaps

- **Roles granted directly to a user, rather than to a group, aren't reverted.** Only groups' roles are exhaustive.
  None exist today: grant roles to groups instead.
- **Grants made in the UI last until the apps stack is next applied**, which is on merge to `main`.
- **GlitchTip's `ENABLE_ORGANIZATION_CREATION` isn't set explicitly.** Set it to `false` in `tfmodules/glitchtip`.
- **Wedding links logins to existing accounts by email** without checking `email_verified` (`omelette_wedding/auth.py`
  in the wedding repo). Keycloak doesn't allow two users to share an email, which limits this, but it should match on
  `sub` or check `email_verified`.

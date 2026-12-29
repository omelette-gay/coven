# Vikunja

Deploys [Vikunja](https://vikunja.io/) (task lists and kanban boards) with the official chart, a CNPG Postgres
cluster backed up to GCS, and Keycloak SSO.

## SSO

Logging in is only through Keycloak (`auth.local.enabled: false`, registration off). Vikunja can't require a role or
group claim, so anyone in the realm can log in and gets their own account, which can create projects but sees nobody
else's unless they're shared with it. See [single sign-on](../../docs/sso.md).

Accounts are linked to Keycloak by issuer and `sub`, not email, so changing someone's email in Keycloak doesn't move
or take over an account.

## Backups

- **Database:** the CNPG Barman Cloud plugin archives WAL continuously and takes a base backup at 09:00 and 21:00 to
  `gs://<backup_bucket>/cnpg/<namespace>/`. With no `backup_bucket` (the testlab) it isn't backed up. See
  [backups and recovery](../../docs/backups-and-recovery.md).
- **Attachments:** these are stored in the `vikunja` bucket of a RustFS object store in the namespace (the
  [object-store](../object-store/) module). RustFS's volume is backed up by the Longhorn recurring job in
  `longhorn_recurring_job_name`, which has to be set before first deploying. Restoring it is tested every month (see the
  [volume-restore-test](../volume-restore-test/) module).

## Running more than one copy

Vikunja runs as a single pod; only the database has a standby. Keeping files in RustFS means the app has no volume
of its own, but more replicas still wouldn't work: every copy runs the scheduled jobs (reminder and overdue emails,
webhooks) with no locking, so each would be sent once per pod, and the cache and rate limits are in memory unless
Redis is configured. RustFS itself is also a single pod.

## Rotating secrets

- **Keycloak client secret:** increase `keycloak_secret_revision` by one. It writes a new secret to Keycloak and the
  `vikunja-oidc` Secret, and changes a pod annotation so Vikunja restarts and reads it.
- **`service.secret`:** this signs login sessions. It's generated into Vault at `<namespace>/service-secret`
  (`vikunja/service-secret` by default); increase the `service_secret` module's `revision` and restart Vikunja.
  Everyone is logged out.

## MCP

Vikunja 2.8 has an MCP server at `/api/v2/mcp`, which only takes Vikunja API tokens with the `mcp:access` scope.
claude.ai's custom connectors need OAuth, so an [agentgateway](../agentgateway/) in the namespace takes over that path
(and its OAuth metadata), and everything else on the host still goes to Vikunja. See
[ADR 008](../../docs/adr/008-put-an-oauth-gateway-in-front-of-vikunjas-mcp-server.md).

- MCP clients log in through Keycloak with the `vikunja-mcp` client, whose access tokens carry the person's
  `vikunja_mcp_token` user attribute and have the MCP endpoint's URL as their audience. The gateway swaps the access
  token for that Vikunja token, so Vikunja checks that person's own permissions.
- The attribute is added to the realm's user profile by the platform stack
  (`tfmodules/stack-platform/keycloak-user-profile.tf`).
- Only claude.ai can log in: the client only allows its callback addresses. Vikunja API tokens are no longer accepted
  at `/api/v2/mcp`, so other MCP clients such as Claude Code can't use it. The rest of the API (`/api/v1`) still takes
  them.

### Letting Claude use Vikunja

Claude reaches Vikunja through its MCP server at `https://tasks.omelette.gay/api/v2/mcp`, as you, through the
`vikunja-mcp` client. This is for claude.ai: the client only allows claude.ai's callback addresses, so other MCP
clients, such as Claude Code, can't log in. Vikunja's MCP server only takes Vikunja's own API tokens, so each person
keeps one in their Keycloak account, and a gateway swaps it in for their Keycloak login. This is unusual: it's the
only place we keep a secret in Keycloak rather than Vault. See
[ADR 008](../../docs/adr/008-put-an-oauth-gateway-in-front-of-vikunjas-mcp-server.md) for why.

#### 1. Create a Vikunja API token

In Vikunja, open **Settings → API Tokens** and create a token:

- **Title:** something like `Claude`, so you know what it's for.
- **Expiry:** when it expires, Claude stops working until you create a new one and repeat step 2. Pick a date you'll
  remember, or no expiry.
- **Permissions:** tick **mcp → access**, and the read, create and update permissions for whatever Claude should work
  with (projects, tasks, labels, comments and so on). **Leave every delete permission unticked.** Vikunja has no
  trash or undo, and the token's permissions are the only thing stopping Claude deleting things.

Copy the token. Vikunja only shows it once.

#### 2. Add it to your Keycloak account

Go to your account page (`https://auth.coven.omelette.gay/auth/realms/omelette.gay/account`), open **Personal info**,
paste the token into **Vikunja MCP token**, and save.

An admin can also set it for someone in the admin console: `omelette.gay` realm → **Users** → the user → **Details**.

#### 3. Connect claude.ai

In claude.ai, go to **Settings → Connectors → Add custom connector**:

- **URL:** `https://tasks.omelette.gay/api/v2/mcp`
- **Advanced settings:** the OAuth client ID and secret, from the `vikunja-mcp-oidc` Secret. An admin can read them
  with `kubectl get secret vikunja-mcp-oidc -n vikunja -o jsonpath='{.data.client_id}' | base64 -d` (and the same
  for `client_secret`).

claude.ai sends you to Keycloak to log in, and then Claude can use Vikunja as you.

#### Changing or revoking it

- **To replace the token**, paste the new one on your account page. Claude picks it up when its access token is next
  refreshed, within a few minutes.
- **To revoke Claude's access**, delete the token in Vikunja's settings. That takes effect straight away. Clearing the
  attribute in Keycloak also works, once Claude's current access token expires (5 minutes).
- If a token might have leaked, delete it in Vikunja, not just in Keycloak: it works against Vikunja's API on its
  own.

### Rotating the MCP client secret

Increase `mcp_keycloak_secret_revision` by one. It writes a new secret to Keycloak and the `vikunja-mcp-oidc` Secret.
claude.ai keeps its own copy, so each connector has to be updated with the new secret.

## Database image

The database takes its image from the shared ClusterImageCatalog (through the
[postgres-cluster](../postgres-cluster/README.md) module, see
[ADR 009](../../docs/adr/009-take-postgres-images-from-a-shared-image-catalog.md)), at the major version set in
`main.tf`. Changing the major upgrades the database in place.

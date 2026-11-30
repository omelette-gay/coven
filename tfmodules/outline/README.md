# Outline

Deploys [Outline](https://www.getoutline.com/) (a wiki for shared documents) with bjw-s `app-template`, a CNPG
Postgres database backed up to GCS, attachments in a RustFS bucket served on its own public host, Valkey, and
Keycloak SSO. Outline has an MCP server, so Claude can read and edit documents.

Outline is under the BUSL 1.1, which only forbids offering it as a commercial service to others, so running it for
ourselves is fine. There's no official Helm chart, and the community one bundles Bitnami subcharts we wouldn't use.

## SSO

Logging in is only through Keycloak, and Outline can't require a role or group claim or an invite, so anyone in the
realm can log in. They join the workspace as Viewers, so they can read every collection open to the workspace. Keep
anything only for us in private collections. See [single sign-on](../../docs/sso.md).

- **Accounts are matched by `sub`,** falling back to email only when Keycloak says it's verified.
- **There's no SMTP,** on purpose. With SMTP set, signing in by emailed link becomes a workspace setting, which we
  can't hold in code. That means Outline sends no email notifications.
- **Endpoints come from Keycloak's discovery document** (`OIDC_ISSUER_URL`), including the logout endpoint. Outline
  ignores `OIDC_LOGOUT_URI` when the issuer is set.
- **Logging out of Outline logs out of Keycloak too,** and Keycloak sends you back to Outline. That needs Outline's
  URL in the client's post-logout redirect URIs, or Keycloak refuses the logout with "Invalid redirect uri".

## First deploy: workspace settings

Outline keeps these in its database, not in code, so they're set by hand on first deploy:

1. **One of us logs in first.** The first login creates the workspace and makes that person an admin.
2. **The other logs in once,** and the first promotes them to admin under **Settings → Members**. Admin is a role per
   user in Outline's database. Outline can't take roles from Keycloak, so it can't be granted in `sso-groups.tf`.
3. Under **Settings → Security**:
   - Set the **default role** for new members to **Viewer**. Outline 1.13.0 has no setting to require invites, so this
     is what anyone else in the realm gets.
   - Turn **passkeys** off: they're on by default in a new workspace. Logging in should only be through Keycloak.
4. Under **Settings → Workspace → AI**, turn on **MCP** (see below).

If the database is ever restored to a new install, or recreated, do this again.

## MCP

The MCP server is at `https://<host>/mcp`, and Outline is its own OAuth server for it, so it doesn't need a gateway
like Vikunja's. An admin has to turn it on (step 4 above). Access tokens last an hour and refresh tokens 30 days
(`OAUTH_PROVIDER_*`).

Dynamic client registration is off (`OAUTH_DISABLE_DCR`), so clients can't register themselves. claude.ai
identifies itself with a Client ID Metadata Document instead. Unlike Grist, Outline can't limit which hosts those
documents come from, so another client that publishes one could still ask to connect. It can only act as someone who
logs in through Keycloak and approves it, with that person's access.

To connect, add a custom connector in claude.ai with the URL `https://<host>/mcp`, and log in when asked.

The `write` scope includes deleting, but deleted documents go to Outline's trash and can be restored from there. If
MCP is turned off in the settings, nothing alerts: we'll notice when Claude can't connect.

## Storage and backups

- **Database** (documents and their history, users, collections, and the OAuth server's clients and tokens): the CNPG
  Barman Cloud plugin archives WAL continuously and takes a base backup at 10:30 and 22:30 to
  `gs://<backup_bucket>/cnpg/<namespace>/`. With no `backup_bucket` (the testlab) it isn't backed up. See
  [backups and recovery](../../docs/backups-and-recovery.md).
- **`SECRET_KEY`** encrypts secrets Outline keeps in the database. It's generated into Vault at
  `<namespace>/secret-key`, and **a database restore needs it**. Never rotate it.
- **Attachments and images** are in the `outline` bucket of a RustFS object store in the namespace (the
  [object-store](../object-store/) module). RustFS's volume is backed up by the Longhorn recurring job in
  `longhorn_recurring_job_name`, which has to be set before first deploying.
- **Valkey** only holds job queues, real-time collaboration state and rate limits, in memory. Logins are signed
  cookies, so a Valkey restart doesn't log anyone out.

## Files

Browsers upload and download attachments directly from RustFS, with presigned URLs, so the bucket is served at
`files_host` through the object-store module's `public_api`, with CORS for Outline's origin. The bucket stays
private: every request needs a signature. Presigned URLs have to be made against the public host, as the signature
covers it, so the Outline server reads and writes through that host as well, going out through Traefik. On the
testlab, that needs a host alias and Vault's CA, as for Keycloak.

## Network

A NetworkPolicy limits the Outline server to its database, Valkey, Traefik (for Keycloak and the files host) and HTTPS
to public addresses. It needs those to fetch images pasted by link and claude.ai's client metadata document.
Private ranges are excluded, so a pasted link can't reach the cluster or the home network.

## Updates

Outline runs database migrations when it starts. Updates roll, one new pod at a time (`maxUnavailable: 0`), with a
short `preStop` sleep so Traefik stops sending requests to the old pod before it shuts down. Read the release notes
before a minor or major update, in case a migration can't run alongside the old version.

More than one replica works, as pods share collaboration state through Valkey, but one is enough for us.

On the testlab, nothing was lost from a stream of edits during a rollout. If the database restarts, `/_health` returns
500 until it's back and Outline reconnects by itself. Editing one document more than about 100 times a minute gets
429s, which a fast script can hit.

## Monitoring

- Readiness checks `/_health`, which also checks the database and Valkey. Liveness is a TCP check, so a database
  outage makes the pod unready rather than restarting it.
- A blackbox `Probe` checks `https://<host>/_health`, so a broken dependency raises `HttpProbeFailed` too.
- Outline has no Prometheus metrics. Its JSON logs go to Loki through Alloy.
- Error reports to GlitchTip (`SENTRY_DSN`) wait for #109.

## Rotating secrets

- **Keycloak client secret:** increase `keycloak_secret_revision` by one. It writes a new secret to Keycloak and the
  `outline-oidc` Secret, and changes a pod annotation so Outline restarts and reads it.
- **`UTILS_SECRET`:** generated into Vault at `<namespace>/utils-secret`. Increase the `utils_secret` module's
  `revision` and restart Outline.
- **`SECRET_KEY`:** never. See above.
- **Valkey's password:** see the [valkey](../valkey/) module.

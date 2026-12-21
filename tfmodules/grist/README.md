# Grist

Deploys [Grist](https://www.getgrist.com/) (spreadsheet-databases for structured shared data) with bjw-s
`app-template`, a CNPG Postgres home database backed up to GCS, documents in a versioned RustFS bucket, Valkey, and
Keycloak SSO. It runs the full edition, for its MCP server. See
[ADR 010](../../docs/adr/010-run-grists-full-edition-with-a-gvisor-formula-sandbox.md).

## SSO

Logging in is only through Keycloak, and Grist can't require a role or group claim, so anyone in the realm can log
in. Everyone gets a personal site and can create team sites (at `/o/<site>/`). Whoever creates a team site owns it,
and sees nobody else's unless they're invited. See [single sign-on](../../docs/sso.md).

- **Accounts are matched by email, not `sub`,** and Grist refuses a login whose email isn't verified. Keycloak marks
  an email unverified when someone changes it, so nobody can take over an account by switching to its address. But if
  someone changes their own email, Grist sees a new user once it's verified, and their old account has to be shared
  with the new one.
- **Only one person is the install admin** (`admin_username`), who can open the Admin Panel at `/admin`. Grist knows
  them by email, which the module reads from their Keycloak account, so changing that email moves the role with it.
  Grist creates that user when it starts, before they've logged in, so their name shows as their email address until
  they change it in their profile settings.

## Formulas and the sandbox

Formulas are Python that runs on the server, written by anyone who can edit a document, including Claude through MCP.
They run in gVisor (`GRIST_SANDBOX_FLAVOR=gvisor`), which ships in the image and runs unprivileged with the
`SYS_PTRACE` capability. On the testlab, a hostile formula couldn't read Grist's environment, other documents, a
service account token (none is mounted) or the network: the sandbox has none. If gVisor ever stops working, `pyodide`
is the other safe choice. Never run formulas unsandboxed.

The Grist server itself is limited by a NetworkPolicy to its database, Valkey, RustFS, the other Grist pods, Keycloak
(through Traefik) and HTTPS to public addresses, which it needs to fetch claude.ai's client metadata document.

## The boot key

Grist prints a boot key in its logs on every start, and keeps it in the home database. Signing in at `/boot` with it
logs you in as the install admin, so `/boot` is blocked at Traefik, including under `/o/<site>/` and in any mix of
case. In an emergency, it still works through a port-forward:

```sh
kubectl port-forward -n grist deploy/grist 8484
```

## Storage and backups

- **Home database** (users, sites and who can access what): the CNPG Barman Cloud plugin archives WAL continuously
  and takes a base backup at 10:00 and 22:00 to `gs://<backup_bucket>/cnpg/<namespace>/`. With no `backup_bucket`
  (the testlab) it isn't backed up. See [backups and recovery](../../docs/backups-and-recovery.md).
- **Documents** are in the `grist-docs` bucket of a RustFS object store in the namespace (the
  [object-store](../object-store/) module), with versioning on. RustFS's volume is backed up by the Longhorn
  recurring job in `longhorn_recurring_job_name`, which has to be set before first deploying.
- **Document history:** every save is a version in the bucket, and Grist lists them as snapshots, which can be opened
  and restored from the document's menu. Grist prunes them itself, keeping one per hour for 25 hours, one per day for
  32 days, one per week for 12 weeks, one per month for 8 years and one per year after that
  (`GRIST_SNAPSHOT_TIME_CAP`). This is how a change made by mistake, including by Claude, is undone.
- **Valkey** holds login sessions and, probably, the MCP OAuth server's refresh tokens, on its own volume so they
  survive restarts. It isn't backed up: losing it logs everyone out and means reconnecting Claude.
- `/persist` is an `emptyDir`, only a working copy of open documents.

## Updates

Grist does `Recreate` updates: the old pod stops before the new one starts, so Grist is down for about 30 seconds
during a deploy. It can't do rolling updates, because the worker has a fixed ID (below) and two pods would both be it.
If the home database or Valkey restarts, Grist is unready for a few seconds and recovers by itself.

## The document worker's ID

Grist records which worker has each document in Valkey, which keeps its data across restarts. By default the worker's
ID and address are the pod's IP, so after a reboot or crash, where the old pod didn't deregister, its documents were
still assigned to an IP nothing had. API and MCP calls on them failed with `connect EHOSTUNREACH` until someone
opened the document in a browser, the only path that drops a dead worker
([grist-core#1639](https://github.com/gristlabs/grist-core/issues/1639); see the
[2026-12-20 incident](../../docs/incidents/2026-12-20-grist-doc-api-calls-routed-to-unreachable-pod-ip-after-cluster-reboot.md)).
`GRIST_DOC_WORKER_ID` is fixed at `grist` and `APP_DOC_INTERNAL_URL` is the Service, so the assignments stay valid
whichever pod is running. If you ever run more than one Grist pod, each needs its own ID and address.

## MCP

The MCP server is at `/api/mcp`, and Grist is its own OAuth server for it, so it doesn't need a gateway like Vikunja's.
Dynamic client registration is off. Only claude.ai and claude.com can connect, identifying themselves with a Client ID
Metadata Document. Access tokens last an hour and refresh tokens 60 days. A connection can be read-only, but write
access includes deleting, so document history is the undo.

To connect, add a custom connector in claude.ai with the URL `https://<host>/api/mcp`, and log in when asked.

## Licence

The MCP server and the OAuth server are full edition features. A new install starts a 30-day trial, after which they
switch off until Grist is activated; everything else keeps working. The free activation key is tied to the install
ID, which is kept in the home database, so it survives restarts and restores from backup, but a new database needs a
new key.

## Rotating secrets

- **Keycloak client secret:** increase `keycloak_secret_revision` by one. It writes a new secret to Keycloak and the
  `grist-oidc` Secret, and changes a pod annotation so Grist restarts and reads it.
- **Session secret:** generated into Vault at `<namespace>/session-secret`. Increase the `session_secret` module's
  `revision` and restart Grist. Everyone is logged out.
- **Valkey's password:** see the [valkey](../valkey/) module.

## Misleading log lines

- `GRIST_ENABLE_OIDC_SERVER is set but REDIS_URL is not: The OIDC server has been disabled` appears at every start.
  Its condition is the wrong way round: the OAuth server is running.
- `did not find an appropriately named example workspace in deployment` is harmless.

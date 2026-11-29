# 010: Run Grist's full edition, with formulas sandboxed by gVisor

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-11-29 |
| **Related** | #121; [ADR 008](./008-put-an-oauth-gateway-in-front-of-vikunjas-mcp-server.md); [grist module](../../tfmodules/grist/) |

## Context

We wanted Grist at `records.omelette.gay` for structured shared data, and for Claude to read and edit it from
claude.ai over MCP.

Grist comes in two editions from the same image. `grist-core` is open source and has the OIDC login we use. The MCP
server and the OAuth server MCP clients log in through are only in the full edition (`GRIST_SERVER_EDITION=full`),
whose extra code isn't open source. The full edition is free for self-hosting, but after a 30-day trial its paid
features switch off until it's activated with a key. The key is free, renewed yearly, and tied to an install ID kept in
the home database.

Formulas are Python that runs on the server, and anyone who can edit a document can write one, including Claude. With no
sandbox, a formula can read Grist's environment (the database password, S3 keys and session secret) and reach the
cluster network. Grist supports two sandboxes: gVisor, which ships in the image, and Pyodide, which runs Python in
WebAssembly.

## Decision

**Run the full edition**, with its MCP server and OAuth server on, limited to clients that identify themselves as
claude.ai or claude.com with a Client ID Metadata Document. Apply for the free activation key once it's on coven.

**Sandbox formulas with gVisor**, in its unprivileged mode, which needs the `SYS_PTRACE` capability and nothing else.
On the testlab, a hostile formula couldn't read the environment, other documents or the network. The Grist server
itself is also limited by a NetworkPolicy.

## Alternatives considered

- **grist-core, with an MCP server of our own.** Grist's REST API takes per-person API keys, so claude.ai would need an
  OAuth gateway in front, as Vikunja does (ADR 008), with each person's Grist key in their access token. It's more to
  run and to secure than Grist's own OAuth server, which issues tokens per person with scopes such as read-only.
- **Pyodide.** It needs no extra capability. We didn't test it, as gVisor worked first time; it stays as the fallback
  if gVisor stops working.
- **No sandbox.** Ruled out: anyone who can edit a document would have the Grist server's secrets.

## Consequences

- We depend on closed-source code and a yearly key. If the key lapses, MCP and the OAuth server switch off and Claude
  loses access, but Grist itself keeps working, as login and everything else are in grist-core. There's no alert for
  this; we'll notice when Claude can't connect.
- A new home database (for example after rebuilding without a backup) has a new install ID and needs a new key.
- The Grist container has `SYS_PTRACE`, which a process that escaped Grist could use against other processes in the
  same container. It has no service account token and a restrictive NetworkPolicy, which limits what it could reach.
- If we ever want to drop the full edition, removing `GRIST_SERVER_EDITION` and the MCP settings is enough; the data
  is the same.

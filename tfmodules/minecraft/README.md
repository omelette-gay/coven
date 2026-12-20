# Minecraft

Deploys a Minecraft server, with optional world backups and an optional SRV record so players can join by domain name.

- `port` has no default: every game server on the cluster shares strix's load balancer IP, so each needs its own.
- `memory` is the JVM heap in whole gigabytes (e.g. `4G`); Java reads it as GiB, and the pod requests 1Gi more for the JVM's own overhead.
- Set `backups_enabled` to back the world up daily to a restic repository on a separate volume, and
  `longhorn_recurring_job_name` to back that volume up off-site. Restic keeps 7 daily and 4 weekly snapshots, and
  only stores what changed, so the off-site backups only grow by each day's changes.
  The backup sidecar's RCON password and the restic repository's password are generated and kept in Vault
  (`minecraft/<server_id>/rcon` and `minecraft/<server_id>/restic`), and synced into the `<server_id>-rcon-password`
  and `<server_id>-restic-password` Secrets by External Secrets Operator, so they aren't in Terraform state. Without
  the restic password the backups can't be read.
- Set `required_node_labels` to `{ "coven.omelette.gay/location" = "xdc" }` to keep the server on strix, where the
  public IP is.

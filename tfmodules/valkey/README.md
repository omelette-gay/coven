# Valkey

Deploys a single [Valkey](https://valkey.io/) (an open source fork of Redis) into an app's namespace, with the
official chart, a generated password and a NetworkPolicy that only lets the app's pods in.

```hcl
module "valkey" {
  source = "../valkey"

  namespace    = local.namespace
  part_of      = local.namespace # the app's app.kubernetes.io/part-of, for Valkey's pods
  storage_size = "1Gi"           # or leave it out for a cache
}
```

Then, in the app:

- Put `module.valkey.client_pod_labels` on the app's pods. Without them, Valkey's NetworkPolicy refuses their
  connections.
- If the app has its own NetworkPolicy, allow egress to `module.valkey.pod_labels` on `module.valkey.port`.
- Log in as `module.valkey.username`, with the password from `module.valkey.password_secret_name`, key
  `module.valkey.password_secret_key`. If the app takes a URL, Kubernetes can build it from another variable:
  `redis://default:$(REDIS_PASSWORD)@<host>:6379`, as long as `REDIS_PASSWORD` comes first (see
  [grist](../grist/main.tf)).

## Persistence

- **With `storage_size`,** Valkey keeps an append-only file on a Longhorn volume, so its data survives restarts and
  node reboots. Use it when Valkey holds something people would notice losing, such as login sessions.
- **Without it,** Valkey keeps everything in memory, which suits a cache.

Either way, it isn't backed up, and it runs as one pod with `Recreate`, so it's down for a second or two on every
restart.

## The password and the NetworkPolicy

The NetworkPolicy is the main control: the chart's own, which selects its own pods, so it keeps applying whatever its
labels become. Valkey itself can only reach DNS. The password is a backstop, in case the app's side of things ever
stops matching. Whoever can write to Valkey can often act as any user of the app that uses it.

k3s's NetworkPolicy controller lets a new pod in a few seconds after it starts, so an app's first connection attempt
can be refused. Apps that retry don't notice.

The password is generated into Vault at `<namespace>/valkey-password`. To rotate it, increase the `password` module's
`revision`, wait for External Secrets Operator to update the Secret (up to an hour), then restart Valkey and the app.

## Metrics

The chart's `redis_exporter` sidecar is on, with a ServiceMonitor.

# Logging

Installs [Loki](https://grafana.com/oss/loki/) in single-binary mode, with its logs in a RustFS object store (the
[object-store](../object-store/) module), and [Alloy](https://grafana.com/oss/alloy/) on every node, which sends pods'
logs, the systemd journal and Kubernetes events to Loki. Adds Loki to Grafana as a data source. Called by the platform
stack.

Logs are kept for 12 weeks. Loki's volume isn't backed up, as losing logs is acceptable.

Alloy skips Trivy's scan pods: their output is the scan report as compressed base64, which ends up in a
`VulnerabilityReport` anyway. The operator logs the end of a failed scan's output itself (`Scan job container`).

`required_node_labels` keeps Loki, its gateway, its caches and its object store on nodes with those labels. On coven
that's strix, so logging keeps working there when the WireGuard link is down (see
[the cluster overview](../../docs/cluster-overview.md#nodes)). Alloy and Loki's canary run on every node regardless.

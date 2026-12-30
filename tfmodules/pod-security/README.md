# Pod Security

Labels the namespaces k3s creates (`kube-system`, `default`, `kube-public` and `kube-node-lease`) with their Pod
Security level. Every other namespace has its `pod-security.kubernetes.io/enforce` label set where Terraform creates it,
normally to `baseline` (see the [cluster overview](../../docs/cluster-overview.md#pod-security)).

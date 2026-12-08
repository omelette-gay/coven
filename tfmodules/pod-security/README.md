# Pod Security

Cluster-wide parts of Pod Security Admission. Every namespace has a Pod Security level, normally `baseline`, set as
the `pod-security.kubernetes.io/enforce` label where Terraform creates the namespace. This module labels the namespaces k3s creates (`kube-system`, `default`, `kube-public` and `kube-node-lease`), and
installs a ValidatingAdmissionPolicy for namespaces that need host networking.

## Host networking

Pod Security's `baseline` level refuses host networking, and the only level above it, `privileged`, allows everything.
A namespace that needs host networking is `privileged` and labelled `omelette.gay/pod-security-exception=host-network`,
which binds the policy here. The policy enforces every other `baseline` check, so its pods can use host networking and
host ports, but can't be privileged, mount host paths, use host PID or IPC namespaces, or add capabilities beyond what
`baseline` allows.

Self-deploying apps get this from [app-namespace](../app-namespace/) with `pod_security = "host-network"`. They can't
edit their own `Namespace`, so they can't remove the label.

The policy copies the checks in the
[Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/#baseline). If `baseline`
changes in a Kubernetes release, change the policy to match.

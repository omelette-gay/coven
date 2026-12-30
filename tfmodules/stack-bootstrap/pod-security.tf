# Labels the namespaces k3s creates. Every other namespace sets its Pod Security level where it's created.
module "pod_security" {
  source = "../pod-security"
}

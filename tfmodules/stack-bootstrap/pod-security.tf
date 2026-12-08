# Labels the namespaces k3s creates, and installs the policy for namespaces that need host networking. Every other
# namespace sets its Pod Security level where it's created.
module "pod_security" {
  source = "../pod-security"
}

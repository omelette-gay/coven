locals {
  network_policy_policies = {
    # The policies the namespace module creates
    default-network-policies = {
      rules = [{
        apiGroups   = ["networking.k8s.io"]
        apiVersions = ["v1"]
        operations  = ["CREATE", "UPDATE", "DELETE"]
        resources   = ["networkpolicies"]
      }]
      validations = [{
        expression = "!((request.operation == 'DELETE' ? oldObject : object).metadata.name in ['default-deny-ingress', 'allow-same-namespace', 'allow-acme-challenges']) || ${local.can_delete_namespace}"
        message    = "This NetworkPolicy is managed by the coven repo. To let traffic in, add another policy with a different name."
      }]
    }
  }
}

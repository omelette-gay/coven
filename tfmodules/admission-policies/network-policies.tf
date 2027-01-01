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
        expression = "!((request.operation == 'DELETE' ? oldObject : object).metadata.name in ['default-deny-ingress', 'default-deny-egress', 'allow-same-namespace', 'allow-acme-challenges']) || ${local.can_delete_namespace}"
        message    = "This NetworkPolicy is managed by the coven repo. To let traffic in, add another policy with a different name."
      }]
    }

    # Policies only add access, so one that allows egress would undo the namespace module's default-deny-egress
    network-policies-egress = {
      rules = [{
        apiGroups   = ["networking.k8s.io"]
        apiVersions = ["v1"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["networkpolicies"]
      }]
      validations = [{
        expression = "namespaceObject.metadata.?annotations[?'omelette.gay/deny-egress'].orValue('') != 'true' || object.spec.?egress.orValue([]).size() == 0 || ${local.can_delete_namespace}"
        message    = "This namespace isn't allowed any egress. To change that, turn off default_deny_egress for it in the coven repo."
      }]
    }
  }
}

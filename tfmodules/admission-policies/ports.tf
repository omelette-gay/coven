locals {
  port_policies = {
    service-ports = {
      rules = [{
        apiGroups   = [""]
        apiVersions = ["v1"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["services"]
      }]
      # Without this, taking a port off a namespace's list would block every other update to the Service using it,
      # including the one that lets it be deleted
      matchConditions = [{
        name       = "spec-changed"
        expression = "request.operation == 'CREATE' || object.spec != oldObject.spec"
      }]
      variables = [{
        name       = "allowedPorts"
        expression = "namespaceObject.metadata.?annotations[?'omelette.gay/allowed-ports'].orValue('').split(',')"
      }]
      validations = [
        {
          expression = "object.spec.type != 'NodePort'"
          message    = "NodePort Services are not allowed. Use an Ingress for a website, or a LoadBalancer for anything else."
        },
        {
          expression = "object.spec.?externalIPs.orValue([]).size() == 0"
          message    = "externalIPs are not allowed, as they can take over another service's address."
        },
        {
          expression = "object.spec.type != 'LoadBalancer' || object.spec.ports.all(p, (string(p.port) + '/' + p.protocol) in variables.allowedPorts)"
          message    = "Every LoadBalancer port must be one this namespace is allowed to use: to allow it, add it to the namespace's omelette.gay/allowed-ports annotation in the coven repo (allowed_ports in the namespace module)."
        },
      ]
    }
  }
}

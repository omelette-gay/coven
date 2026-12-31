terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

locals {
  name = "service-ports"
}

resource "kubernetes_manifest" "policy" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata = {
      name = local.name
    }
    spec = {
      failurePolicy = "Fail"
      matchConstraints = {
        resourceRules = [{
          apiGroups   = [""]
          apiVersions = ["v1"]
          operations  = ["CREATE", "UPDATE"]
          resources   = ["services"]
        }]
      }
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
          message    = "Every LoadBalancer port must be one this namespace is allowed to use: to allow it, add it to the namespace's omelette.gay/allowed-ports annotation in the coven repo (allowed_ports in the app-namespace module, for a self-deploying app)."
        },
      ]
    }
  }
}

# With no matchResources, this applies to every namespace
resource "kubernetes_manifest" "binding" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata = {
      name = local.name
    }
    spec = {
      policyName        = kubernetes_manifest.policy.manifest.metadata.name
      validationActions = ["Deny"]
    }
  }
}

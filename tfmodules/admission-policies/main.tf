terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# Each file has the policies for one area. They all need rules and validations, and can have variables, matchConditions
# and excluded_namespaces.
locals {
  policies = merge(
    local.hostname_policies,
    local.port_policies,
    local.database_policies,
    local.traefik_policies,
    local.network_policy_policies,
    local.certificate_policies,
  )

  # Whether the request is from Terraform, an admin, or Kubernetes deleting everything in a namespace that's being
  # deleted. Apps can't delete their own Namespace
  can_delete_namespace = "authorizer.group('').resource('namespaces').name(request.namespace).check('delete').allowed()"
}

resource "kubernetes_manifest" "policy" {
  for_each = local.policies

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata = {
      name = each.key
    }
    spec = merge(
      {
        failurePolicy = "Fail"
        matchConstraints = {
          resourceRules = each.value.rules
        }
        validations = each.value.validations
      },
      { for field in ["variables", "matchConditions"] : field => each.value[field] if can(each.value[field]) },
    )
  }
}

# These apply to every namespace, apart from any in excluded_namespaces
resource "kubernetes_manifest" "binding" {
  for_each = local.policies

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata = {
      name = each.key
    }
    spec = merge(
      {
        policyName        = kubernetes_manifest.policy[each.key].manifest.metadata.name
        validationActions = ["Deny"]
      },
      { for field, namespaces in { matchResources = try(each.value.excluded_namespaces, []) } : field => {
        namespaceSelector = {
          matchExpressions = [{
            key      = "kubernetes.io/metadata.name"
            operator = "NotIn"
            values   = namespaces
          }]
        }
      } if length(namespaces) > 0 },
    )
  }
}

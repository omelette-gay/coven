terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# Each file has the policies for one area. They all need rules and validations, and can have variables and
# matchConditions.
locals {
  policies = merge(
    local.hostname_policies,
    local.port_policies,
  )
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

# With no matchResources, these apply to every namespace
resource "kubernetes_manifest" "binding" {
  for_each = local.policies

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata = {
      name = each.key
    }
    spec = {
      policyName        = kubernetes_manifest.policy[each.key].manifest.metadata.name
      validationActions = ["Deny"]
    }
  }
}

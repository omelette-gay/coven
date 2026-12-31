# Multus's own namespace isolation doesn't cover its default-network annotation, so it can't be relied on to keep apps
# off each other's networks. This does it instead.
#
# Multus reads the annotations when it sets up a pod's network, which can be long after the pod was created (after a
# reboot, for example), so updates are checked too. A pod's networks are only checked if they've changed: otherwise,
# taking one off a namespace's list would block every other update to the pods using it. Apps can't write to pods/status,
# the other way to change a pod's annotations.
locals {
  networks_policy_name = "multus-networks"

  networks_annotation        = "k8s.v1.cni.cncf.io/networks"
  default_network_annotation = "v1.multus-cni.io/default-network"
}

resource "kubernetes_manifest" "networks_policy" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata = {
      name = local.networks_policy_name
    }
    spec = {
      failurePolicy = "Fail"
      matchConstraints = {
        resourceRules = [{
          apiGroups   = [""]
          apiVersions = ["v1"]
          operations  = ["CREATE", "UPDATE"]
          resources   = ["pods"]
        }]
      }
      variables = [
        {
          name       = "networks"
          expression = "object.metadata.?annotations[?'${local.networks_annotation}'].orValue('')"
        },
        {
          name       = "networksUnchanged"
          expression = "request.operation == 'UPDATE' && variables.networks == oldObject.metadata.?annotations[?'${local.networks_annotation}'].orValue('')"
        },
        {
          name       = "allowedNetworks"
          expression = "namespaceObject.metadata.?annotations[?'omelette.gay/allowed-networks'].orValue('').split(',').filter(n, n != '')"
        },
      ]
      validations = [
        {
          expression = "!(object.metadata.?annotations.orValue({}).exists(k, k == '${local.default_network_annotation}'))"
          message    = "The ${local.default_network_annotation} annotation is not allowed, as it replaces the pod network."
        },
        {
          # Names only match if they're bare, so this also refuses networks in other namespaces, and the JSON form, which
          # can ask for a different IP or MAC address
          expression = "variables.networksUnchanged || variables.networks == '' || variables.networks.split(',').all(n, n.trim() in variables.allowedNetworks)"
          message    = "${local.networks_annotation} can only list, by name, networks this namespace is allowed to use: to allow one, add it to the namespace's omelette.gay/allowed-networks annotation in the coven repo."
        },
        {
          # Pod Security's baseline level stops a container from adding it back
          expression = "variables.networksUnchanged || variables.networks == '' || (object.spec.containers + object.spec.?initContainers.orValue([])).all(c, c.?securityContext.?capabilities.?drop.orValue([]).exists(d, d in ['ALL', 'NET_RAW']))"
          message    = "Every container and init container in a pod with an extra network must drop the NET_RAW capability, so that it can't pretend to be another device on that network."
        },
      ]
    }
  }
}

# With no matchResources, this applies to every namespace
resource "kubernetes_manifest" "networks_policy_binding" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata = {
      name = local.networks_policy_name
    }
    spec = {
      policyName        = kubernetes_manifest.networks_policy.manifest.metadata.name
      validationActions = ["Deny"]
    }
  }
}

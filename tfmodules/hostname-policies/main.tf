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
  # The hostnames the object's namespace is allowed. Splitting an empty string gives a list with an empty string in it,
  # which would match a rule with no host, so leave that out
  hostnames_variable = {
    name       = "hostnames"
    expression = "namespaceObject.metadata.?annotations[?'omelette.gay/allowed-hostnames'].orValue('').split(',').filter(h, h != '')"
  }

  allowed_message = "to allow it, add it to the namespace's omelette.gay/allowed-hostnames annotation in the coven repo (allowed_hostnames in the app-namespace module, for a self-deploying app)."

  policies = {
    hostnames-ingress = {
      rules = [{
        apiGroups   = ["networking.k8s.io"]
        apiVersions = ["v1"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["ingresses"]
      }]
      validations = [
        {
          expression = "!has(object.spec.defaultBackend)"
          message    = "Default backends are not allowed, as they serve every hostname."
        },
        {
          expression = "object.spec.?rules.orValue([]).all(r, r.?host.orValue('') in variables.hostnames)"
          message    = "Every rule needs a host this namespace is allowed to serve: ${local.allowed_message}"
        },
        {
          expression = "object.spec.?tls.orValue([]).all(t, t.?hosts.orValue([]).all(h, h in variables.hostnames))"
          message    = "Every TLS host must be one this namespace is allowed to serve: ${local.allowed_message}"
        },
      ]
    }

    # A policy can't parse Traefik's rules, so this only accepts ones simple enough to check: a Host, narrowed by any
    # number of other matchers. As they're all joined with &&, none of them can match another host.
    hostnames-ingressroute = {
      rules = [{
        apiGroups   = ["traefik.io"]
        apiVersions = ["v1alpha1"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["ingressroutes"]
      }]
      validations = [
        {
          expression = "object.spec.routes.all(r, r.match.matches(r'^Host\\(`[^`]+`\\)( && !?[A-Za-z]+\\(`[^`]*`(, ?`[^`]*`)?\\))*$'))"
          message    = "Each route's match must start with Host(`...`) and only add matchers with &&. Use a route for each host instead of ||."
        },
        {
          # The host is between the first two backticks. If there aren't any, the check above refuses it
          expression = "object.spec.routes.all(r, r.match.split('`').size() > 1 && r.match.split('`')[1].lowerAscii() in variables.hostnames)"
          message    = "Every route's Host must be one this namespace is allowed to serve: ${local.allowed_message}"
        },
      ]
    }

    hostnames-external-dns = {
      rules = [
        {
          apiGroups   = ["networking.k8s.io"]
          apiVersions = ["v1"]
          operations  = ["CREATE", "UPDATE"]
          resources   = ["ingresses"]
        },
        {
          apiGroups   = [""]
          apiVersions = ["v1"]
          operations  = ["CREATE", "UPDATE"]
          resources   = ["services"]
        },
      ]
      validations = [
        {
          # The prefix also covers external-dns's older annotations, external-dns.alpha.kubernetes.io/
          expression = "object.metadata.?annotations.orValue({}).all(k, !k.startsWith('external-dns.') || k == 'external-dns.kubernetes.io/hostname')"
          message    = "external-dns.kubernetes.io/hostname is the only external-dns annotation allowed."
        },
        {
          expression = "object.metadata.?annotations[?'external-dns.kubernetes.io/hostname'].orValue('').split(',').all(h, h.trim() == '' || h.trim() in variables.hostnames)"
          message    = "external-dns's hostnames must be ones this namespace is allowed to serve: ${local.allowed_message}"
        },
      ]
    }
  }
}

resource "kubernetes_manifest" "policy" {
  for_each = local.policies

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata = {
      name = each.key
    }
    spec = {
      failurePolicy = "Fail"
      matchConstraints = {
        resourceRules = each.value.rules
      }
      variables   = [local.hostnames_variable]
      validations = each.value.validations
    }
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

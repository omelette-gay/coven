# Traefik serves any certificate its routes' Secrets have, for the names inside it. A policy can't read those, so these
# limit who can make certificates, and what names they can ask for.
locals {
  # What a certificate can be for: the namespace's hostnames, its own Services, or a name with no dots, such as
  # "localhost", which isn't a public hostname
  certificate_name_allowed = "(n in variables.hostnames || !n.contains('.') || ['.' + request.namespace, '.' + request.namespace + '.svc', '.' + request.namespace + '.svc.cluster.local'].exists(s, n.endsWith(s)))"

  # Without this, taking a hostname off a namespace's list would block every other update to what uses it, including the
  # one that lets it be deleted
  certificate_spec_changed = {
    name       = "spec-changed"
    expression = "request.operation == 'CREATE' || object.spec != oldObject.spec"
  }

  certificate_policies = {
    certificates-names = {
      rules = [{
        apiGroups   = ["cert-manager.io"]
        apiVersions = ["v1"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["certificates"]
      }]
      matchConditions = [local.certificate_spec_changed]
      variables       = [local.hostnames_variable]
      validations = [
        {
          expression = "(object.spec.?dnsNames.orValue([]) + [object.spec.?commonName.orValue('')]).all(n, ${local.certificate_name_allowed})"
          message    = "Every name must be one this namespace is allowed to serve, or one of its own Services: ${local.allowed_message}"
        },
        {
          expression = "!has(object.spec.literalSubject)"
          message    = "literalSubject is not allowed. Use commonName or dnsNames."
        },
      ]
    }

    # The names in a CertificateRequest are encoded, so they can't be checked. An Issuer chooses what's in the certificates
    # it returns, and cert-manager doesn't check their names
    certificates-requests = {
      rules = [{
        apiGroups   = ["cert-manager.io"]
        apiVersions = ["v1"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["certificaterequests", "issuers"]
      }]
      # cert-manager's chart creates test requests here, from another account, when it's installed
      excluded_namespaces = ["cert-manager"]
      validations = [{
        expression = "request.userInfo.username == 'system:serviceaccount:cert-manager:cert-manager' || ${local.can_delete_namespace}"
        message    = "Issuers and CertificateRequests are managed by the coven repo and cert-manager. Create a Certificate that uses a ClusterIssuer instead."
      }]
    }

    # The operators put these resources' names, and any extra names they ask for, in the certificates they make
    certificates-databases = {
      rules = [
        {
          apiGroups   = ["postgresql.cnpg.io"]
          apiVersions = ["*"]
          operations  = ["CREATE", "UPDATE"]
          resources   = ["clusters", "databaseroles"]
        },
        {
          apiGroups   = ["k8s.mariadb.com"]
          apiVersions = ["*"]
          operations  = ["CREATE", "UPDATE"]
          resources   = ["mariadbs", "externalmariadbs", "maxscales"]
        },
      ]
      matchConditions = [local.certificate_spec_changed]
      variables       = [local.hostnames_variable]
      validations = [
        {
          expression = "(object.spec.?certificates.?serverAltDNSNames.orValue([]) + object.spec.?tls.?serverCertAdditionalNames.orValue([])).all(n, ${local.certificate_name_allowed})"
          message    = "Every extra name for the database's certificate must be one this namespace is allowed to serve, or one of its own Services: ${local.allowed_message}"
        },
        {
          expression = "!has(object.spec.clientCertificate) || [object.spec.name].all(n, ${local.certificate_name_allowed})"
          message    = "A role with a client certificate can't be named after a hostname, as the certificate is in its name."
        },
        {
          expression = "([object.metadata.name] + object.spec.?managed.?services.?additional.orValue([]).map(s, s.?serviceTemplate.?metadata.?name.orValue(''))).all(n, !n.contains('.'))"
          message    = "Databases and their extra Services can't have dots in their names, as the names go in their certificates."
        },
      ]
    }

    # Traefik doesn't check a Secret's type, so this goes by its keys
    certificates-secrets = {
      rules = [{
        apiGroups   = [""]
        apiVersions = ["v1"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["secrets"]
      }]
      # These have components that make their own certificates, and apps can't deploy to them
      excluded_namespaces = ["cert-manager", "cnpg-system", "external-secrets", "kube-system", "longhorn-system", "monitoring"]
      matchConditions = [{
        name       = "certificate-changed"
        expression = "'tls.crt' in object.?data.orValue({}) && (request.operation == 'CREATE' || object.?data[?'tls.crt'] != oldObject.?data[?'tls.crt'])"
      }]
      validations = [{
        expression = "request.userInfo.username in ['system:serviceaccount:cert-manager:cert-manager', 'system:serviceaccount:cnpg-system:cnpg-cloudnative-pg', 'system:serviceaccount:mariadb-system:mariadb-operator'] || ${local.can_delete_namespace}"
        message    = "Only cert-manager and the database operators can write a Secret with a tls.crt. Use a cert-manager Certificate, or an annotation on the Ingress."
      }]
    }
  }
}

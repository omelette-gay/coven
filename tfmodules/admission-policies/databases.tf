locals {
  database_policies = {
    # The operator fills in the namespace itself, so the resource's own has to be allowed
    mariadb-references = {
      rules = [{
        apiGroups   = ["k8s.mariadb.com"]
        apiVersions = ["*"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["*"]
      }]
      validations = [
        {
          expression = "[object.spec.?mariaDbRef.?namespace.orValue(''), object.spec.?maxScaleRef.?namespace.orValue('')].all(n, n in ['', request.namespace])"
          message    = "mariaDbRef and maxScaleRef can only refer to this namespace."
        },
        {
          expression = "object.spec.?multiCluster.?members.orValue([]).all(m, m.?externalMariaDbRef.?namespace.orValue('') in ['', request.namespace])"
          message    = "externalMariaDbRef can only refer to this namespace."
        },
      ]
    }
  }
}

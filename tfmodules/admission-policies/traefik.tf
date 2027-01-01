locals {
  traefik_policies = {
    # Traefik calls forwardAuth's address itself, so it could reach anything Traefik can
    traefik-forward-auth = {
      rules = [{
        apiGroups   = ["traefik.io"]
        apiVersions = ["*"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["middlewares"]
      }]
      validations = [{
        expression = "!has(object.spec.forwardAuth)"
        message    = "forwardAuth is not allowed, as Traefik can reach services this namespace can't."
      }]
    }

    # Traefik's internal services include its dashboard. traefik-block-path uses noop
    traefik-internal-services = {
      rules = [{
        apiGroups   = ["traefik.io"]
        apiVersions = ["*"]
        operations  = ["CREATE", "UPDATE"]
        resources   = ["ingressroutes"]
      }]
      validations = [{
        expression = "object.spec.routes.all(r, r.?services.orValue([]).all(s, !s.name.contains('@') || s.name == 'noop@internal'))"
        message    = "noop@internal is the only one of Traefik's internal services that routes can use."
      }]
    }
  }
}

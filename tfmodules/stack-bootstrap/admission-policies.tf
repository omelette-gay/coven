# Limits what can be deployed to each namespace, such as the hostnames and ports in the annotations set where it's created
module "admission_policies" {
  source = "../admission-policies"

  # Otherwise Traefik's Service couldn't be changed
  depends_on = [kubernetes_annotations.kube_system_allowed_ports]
}

moved {
  from = module.hostname_policies
  to   = module.admission_policies
}

moved {
  from = module.port_policy.kubernetes_manifest.policy
  to   = module.admission_policies.kubernetes_manifest.policy["service-ports"]
}

moved {
  from = module.port_policy.kubernetes_manifest.binding
  to   = module.admission_policies.kubernetes_manifest.binding["service-ports"]
}

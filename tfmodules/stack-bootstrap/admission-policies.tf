# Limits what can be deployed to each namespace, such as the hostnames and ports in the annotations set where it's created
module "admission_policies" {
  source = "../admission-policies"

  # Otherwise Traefik's Service couldn't be changed
  depends_on = [kubernetes_annotations.kube_system_allowed_ports]
}

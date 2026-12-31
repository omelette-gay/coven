# Limits each namespace to publishing the ports in its omelette.gay/allowed-ports annotation, set where it's created
module "port_policy" {
  source = "../port-policy"

  # Otherwise Traefik's Service couldn't be changed
  depends_on = [kubernetes_annotations.kube_system_allowed_ports]
}

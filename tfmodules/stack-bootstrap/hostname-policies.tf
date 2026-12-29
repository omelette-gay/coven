# Limits each namespace to serving the hostnames in its omelette.gay/allowed-hostnames annotation, set where it's created
module "hostname_policies" {
  source = "../hostname-policies"
}

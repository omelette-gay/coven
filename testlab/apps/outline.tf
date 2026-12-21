# A wiki for shared documents, with an MCP server for Claude
# Disabled to save memory on the single-node testlab. Uncomment it to test changes to tfmodules/outline.
# module "outline" {
#   source = "../../tfmodules/outline"
#
#   host           = "docs.testlab.omelette.gay"
#   files_host     = "docs-files.testlab.omelette.gay"
#   cluster_issuer = "vault"
#   keycloak_url   = "https://auth.testlab.omelette.gay/auth"
#   keycloak_realm = "omelette.gay"
#   blackbox_prober = {
#     url  = "blackbox-exporter-prometheus-blackbox-exporter.monitoring.svc.cluster.local:9115"
#     path = "/probe"
#   }
#
#   # The testlab has a single node, so a standby wouldn't add anything
#   postgresql_instances      = 1
#   postgresql_preferred_zone = "testlab"
#   postgresql_tolerations    = [{ key = "coven.omelette.gay/location", value = "gs", effect = "NoSchedule" }]
#
#   # The testlab's certificates are from Vault's CA, which the ingress certificate's Secret carries in ca.crt
#   trusted_ca_secret_name = "outline-tls"
# }

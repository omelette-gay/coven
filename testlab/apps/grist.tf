# Spreadsheet-database for structured shared data, with an MCP server for Claude
# Disabled to save memory on the single-node testlab. Uncomment it to test changes to tfmodules/grist.
# module "grist" {
#   source = "../../tfmodules/grist"
#
#   host           = "records.coven.local"
#   cluster_issuer = "vault"
#   keycloak_url   = "https://auth.coven.local/auth"
#   keycloak_realm = "omelette.gay"
#   admin_username = "you" # your testlab Keycloak user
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
#   # Cluster DNS can't resolve the testlab's Keycloak, and its certificate is from Vault's CA, which the ingress
#   # certificate's Secret carries in ca.crt
#   host_aliases           = [{ ip = "192.168.57.100", hostnames = ["auth.coven.local"] }]
#   trusted_ca_secret_name = "grist-tls"
# }

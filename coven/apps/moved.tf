# The GHCR credentials used to be part of the namespace module. This file can go once it has been applied

moved {
  from = module.barcampmanchester_namespace.kubernetes_service_account_v1.ghcr_reader[0]
  to   = module.barcampmanchester_ghcr_credentials.kubernetes_service_account_v1.ghcr_reader
}

moved {
  from = module.barcampmanchester_namespace.vault_kubernetes_auth_backend_role.ghcr_reader[0]
  to   = module.barcampmanchester_ghcr_credentials.vault_kubernetes_auth_backend_role.ghcr_reader
}

moved {
  from = module.barcampmanchester_namespace.kubernetes_manifest.ghcr_secret_store[0]
  to   = module.barcampmanchester_ghcr_credentials.kubernetes_manifest.ghcr_secret_store
}

moved {
  from = module.barcampmanchester_namespace.kubernetes_manifest.ghcr_credentials[0]
  to   = module.barcampmanchester_ghcr_credentials.kubernetes_manifest.ghcr_credentials
}

moved {
  from = module.home_assistant_namespace.kubernetes_service_account_v1.ghcr_reader[0]
  to   = module.home_assistant_ghcr_credentials.kubernetes_service_account_v1.ghcr_reader
}

moved {
  from = module.home_assistant_namespace.vault_kubernetes_auth_backend_role.ghcr_reader[0]
  to   = module.home_assistant_ghcr_credentials.vault_kubernetes_auth_backend_role.ghcr_reader
}

moved {
  from = module.home_assistant_namespace.kubernetes_manifest.ghcr_secret_store[0]
  to   = module.home_assistant_ghcr_credentials.kubernetes_manifest.ghcr_secret_store
}

moved {
  from = module.home_assistant_namespace.kubernetes_manifest.ghcr_credentials[0]
  to   = module.home_assistant_ghcr_credentials.kubernetes_manifest.ghcr_credentials
}

moved {
  from = module.manchestertechnights_namespace.kubernetes_service_account_v1.ghcr_reader[0]
  to   = module.manchestertechnights_ghcr_credentials.kubernetes_service_account_v1.ghcr_reader
}

moved {
  from = module.manchestertechnights_namespace.vault_kubernetes_auth_backend_role.ghcr_reader[0]
  to   = module.manchestertechnights_ghcr_credentials.vault_kubernetes_auth_backend_role.ghcr_reader
}

moved {
  from = module.manchestertechnights_namespace.kubernetes_manifest.ghcr_secret_store[0]
  to   = module.manchestertechnights_ghcr_credentials.kubernetes_manifest.ghcr_secret_store
}

moved {
  from = module.manchestertechnights_namespace.kubernetes_manifest.ghcr_credentials[0]
  to   = module.manchestertechnights_ghcr_credentials.kubernetes_manifest.ghcr_credentials
}

moved {
  from = module.moretobooks_namespace.kubernetes_service_account_v1.ghcr_reader[0]
  to   = module.moretobooks_ghcr_credentials.kubernetes_service_account_v1.ghcr_reader
}

moved {
  from = module.moretobooks_namespace.vault_kubernetes_auth_backend_role.ghcr_reader[0]
  to   = module.moretobooks_ghcr_credentials.vault_kubernetes_auth_backend_role.ghcr_reader
}

moved {
  from = module.moretobooks_namespace.kubernetes_manifest.ghcr_secret_store[0]
  to   = module.moretobooks_ghcr_credentials.kubernetes_manifest.ghcr_secret_store
}

moved {
  from = module.moretobooks_namespace.kubernetes_manifest.ghcr_credentials[0]
  to   = module.moretobooks_ghcr_credentials.kubernetes_manifest.ghcr_credentials
}

moved {
  from = module.pling_org_uk_namespace.kubernetes_service_account_v1.ghcr_reader[0]
  to   = module.pling_org_uk_ghcr_credentials.kubernetes_service_account_v1.ghcr_reader
}

moved {
  from = module.pling_org_uk_namespace.vault_kubernetes_auth_backend_role.ghcr_reader[0]
  to   = module.pling_org_uk_ghcr_credentials.vault_kubernetes_auth_backend_role.ghcr_reader
}

moved {
  from = module.pling_org_uk_namespace.kubernetes_manifest.ghcr_secret_store[0]
  to   = module.pling_org_uk_ghcr_credentials.kubernetes_manifest.ghcr_secret_store
}

moved {
  from = module.pling_org_uk_namespace.kubernetes_manifest.ghcr_credentials[0]
  to   = module.pling_org_uk_ghcr_credentials.kubernetes_manifest.ghcr_credentials
}

moved {
  from = module.wedding_namespace.kubernetes_service_account_v1.ghcr_reader[0]
  to   = module.wedding_ghcr_credentials.kubernetes_service_account_v1.ghcr_reader
}

moved {
  from = module.wedding_namespace.vault_kubernetes_auth_backend_role.ghcr_reader[0]
  to   = module.wedding_ghcr_credentials.vault_kubernetes_auth_backend_role.ghcr_reader
}

moved {
  from = module.wedding_namespace.kubernetes_manifest.ghcr_secret_store[0]
  to   = module.wedding_ghcr_credentials.kubernetes_manifest.ghcr_secret_store
}

moved {
  from = module.wedding_namespace.kubernetes_manifest.ghcr_credentials[0]
  to   = module.wedding_ghcr_credentials.kubernetes_manifest.ghcr_credentials
}

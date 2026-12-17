output "cluster_name" {
  description = "Name of the CNPG Cluster, which its pods carry as the cnpg.io/cluster label"
  value       = local.cluster_name
}

output "host" {
  description = "Host name of the read-write Service, which always points at the primary"
  value       = "${local.cluster_name}-rw"
}

output "app_secret_name" {
  description = "Secret with the app user's credentials and connection details (username, password, uri, ...)"
  value       = "${local.cluster_name}-app"
}

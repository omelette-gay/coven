output "host" {
  description = "Hostname of Valkey's Service"
  value       = "valkey.${var.namespace}.svc.cluster.local"
}

output "port" {
  description = "Port Valkey listens on"
  value       = 6379
}

output "username" {
  description = "ACL user to log in as"
  value       = local.username
}

output "password_secret_name" {
  description = "Kubernetes Secret holding the password"
  value       = module.password.k8s_secret_name
}

output "password_secret_key" {
  description = "Key of the password in password_secret_name"
  value       = local.username
}

output "client_pod_labels" {
  description = "Labels to put on the pods of the app that uses Valkey. Valkey's NetworkPolicy refuses connections from pods without them"
  value       = { "valkey-client" = "true" }
}

output "pod_labels" {
  description = "Labels of Valkey's pods, for the app's own NetworkPolicy egress rules"
  value = {
    "app.kubernetes.io/name"     = "valkey"
    "app.kubernetes.io/instance" = "valkey"
  }
}

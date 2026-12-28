

output "namespace" {
  description = "Namespace the server runs in"
  value       = kubernetes_namespace_v1.this.metadata[0].name
}

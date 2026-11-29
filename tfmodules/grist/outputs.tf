output "namespace" {
  description = "Namespace Grist runs in"
  value       = kubernetes_namespace_v1.grist.metadata[0].name
}

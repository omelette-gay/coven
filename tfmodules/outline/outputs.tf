output "namespace" {
  description = "Namespace Outline runs in"
  value       = kubernetes_namespace_v1.outline.metadata[0].name
}

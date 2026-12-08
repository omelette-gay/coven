output "image_catalog_name" {
  description = "Name of the ClusterImageCatalog this module makes, for PostgreSQL clusters' imageCatalogRef. Available once the catalog exists"
  value       = var.image_catalog_name

  depends_on = [helm_release.image_catalog]
}

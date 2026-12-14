output "grafana_datasource_data" {
  description = "The Loki data source's ConfigMap data, for restarting Grafana when it changes (it reads data sources only at startup)"
  value       = kubernetes_config_map_v1.loki_data_source.data
}

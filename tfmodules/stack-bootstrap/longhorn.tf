module "longhorn" {
  source = "../longhorn"

  tolerations = [local.location_taint]

  backup_bucket = var.backup_bucket

  monitoring_namespace         = module.monitoring_namespace.name
  over_provisioning_percentage = var.longhorn_over_provisioning_percentage

  # its ServiceMonitor needs the CRDs
  depends_on = [helm_release.prometheus_operator_crds]
}

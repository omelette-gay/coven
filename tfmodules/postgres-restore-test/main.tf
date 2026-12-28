terraform {
  required_version = ">= 1.9.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.2.0"
    }
  }
}

locals {
  # renovate: datasource=docker depName=python
  python_image_tag = "3.15.3-alpine3.25@sha256:13776e2caf0d34b5e76aedb7cec8682d4912b694e2cfda15ec7391124c1d211b"

  # Only for psql and pg_dumpall, which can read any older major, so this has to be at least the newest one we run
  # renovate: datasource=docker depName=postgres
  postgres_image_tag = "19.0-alpine3.25@sha256:6b82e2d3451fb17269ec8993e3aaad8e02f8d729c8c207a0a3cb83a3e938b6b8"

  # The ClusterImageCatalog the cnpg module makes (see ADR 009)
  image_catalog = "postgresql"

  # Made by the cnpg module, along with what the tests share
  namespace = "postgres-restore-test"

  chart = "${path.module}/charts/postgres-restore-test"
}

# A local chart rather than kubernetes_manifest, so that the bootstrap stack can use it (see ADR 002)
resource "helm_release" "restore_test" {
  name        = var.name
  namespace   = local.namespace
  chart       = local.chart
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode({
    # The provider only upgrades a local chart when its version or values change, so this makes it notice an edit
    chartHash = sha256(join("", [for file in sort(fileset(local.chart, "**")) : filesha256("${local.chart}/${file}")]))

    schedule = var.schedule
    live = {
      namespace = var.live_namespace
      cluster   = var.live_cluster_name
    }
    backup = {
      destinationPath   = "gs://${var.backup_bucket}${var.backup_path}"
      serverName        = var.backup_server_name
      credentialsSecret = var.credentials_secret
    }
    imageCatalog         = local.image_catalog
    postgresqlMajor      = tonumber(var.postgresql_major)
    storageSize          = var.storage_size
    postgresqlParameters = var.postgresql_parameters
    nodeSelector         = var.zone == null ? {} : { "topology.kubernetes.io/zone" = var.zone }
    # So that it can run in a zone whose node is tainted (ADR 013)
    tolerations   = var.zone == null ? [] : [{ key = "coven.omelette.gay/location", operator = "Exists", effect = "NoSchedule" }]
    prometheusUrl = var.prometheus_url
    images = {
      python   = "python:${local.python_image_tag}"
      postgres = "postgres:${local.postgres_image_tag}"
    }
  })]
}

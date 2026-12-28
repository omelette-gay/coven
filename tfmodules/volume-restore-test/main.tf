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

  # Both made by the longhorn module
  namespace          = "volume-restore-test"
  longhorn_namespace = "longhorn-system"

  chart = "${path.module}/charts/volume-restore-test"
}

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
    claim = {
      namespace = var.claim_namespace
      name      = var.claim_name
    }
    longhornNamespace = local.longhorn_namespace
    storageClass      = "longhorn"
    zone              = var.zone == null ? "" : var.zone
    tolerations       = var.tolerations
    image             = "python:${local.python_image_tag}"
  })]
}

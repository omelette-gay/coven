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
  # The cluster chart names the database cluster <release>-cluster
  cluster_name = "${var.name}-cluster"
}

resource "helm_release" "cluster" {
  name        = var.name
  namespace   = var.namespace
  repository  = "https://cloudnative-pg.github.io/charts"
  chart       = "cluster"
  version     = "0.9.0"
  atomic      = true
  wait        = true
  max_history = 10

  # Two values documents, which Helm merges deeply, so the backup settings can add to `cluster`
  values = concat(
    [yamlencode({
      # The image comes from the shared catalog (see ADR 009). Changing the major upgrades the database in place
      version = { postgresql = var.postgresql_major }
      cluster = merge(
        {
          instances = var.instances
          resources = { requests = { cpu = var.cpu_request, memory = var.memory_request } }
          imageCatalogRef = {
            kind = "ClusterImageCatalog"
            name = var.image_catalog
          }
          initdb = merge(
            { database = var.database },
            var.owner == null ? {} : { owner = var.owner },
          )
          monitoring = {
            enabled = true
            # CNPGClusterHAWarning fires whenever there are fewer than 2 standbys, so with fewer than 3 instances it
            # never stops. It comes back if the cluster is given 3 or more. CNPGClusterHACritical still fires if
            # there's no standby. CNPGClusterHighReplicationLag has the same expression as
            # CNPGClusterPhysicalReplicationLagWarning, and the logical replication rules have nothing to watch, as we
            # have no subscriptions
            prometheusRule = {
              excludeRules = concat(
                [
                  "CNPGClusterHighReplicationLag",
                  "CNPGClusterLogicalReplicationErrors",
                  "CNPGClusterLogicalReplicationErrorsCritical",
                  "CNPGClusterLogicalReplicationLagging",
                  "CNPGClusterLogicalReplicationLaggingCritical",
                  "CNPGClusterLogicalReplicationStopped",
                  "CNPGClusterLogicalReplicationStoppedCritical",
                ],
                var.instances < 3 ? ["CNPGClusterHAWarning"] : [],
              )
            }
          }
        },
        var.storage_size == null ? {} : { storage = { size = var.storage_size } },
        length(var.postgresql_parameters) == 0 ? {} : { postgresql = { parameters = var.postgresql_parameters } },
      )
    })],
    # with no backup (the testlab), the database isn't backed up
    var.backup == null ? [] : [yamlencode({
      cluster = {
        plugins = [{
          name = "barman-cloud.cloudnative-pg.io"
          parameters = {
            # An upgrade to a new major starts a new database system, whose WAL would overwrite the old one's in the
            # same archive, so each major archives under its own name (see docs/backups-and-recovery.md)
            serverName = "${local.cluster_name}-pg${var.postgresql_major}"
          }
        }]
      }
      backups = {
        enabled = true
        method  = "plugin"
        # The Barman Cloud plugin's sidecar in each instance pod, which uses more during backups
        instanceSidecarConfiguration = {
          resources = { requests = { cpu = "10m", memory = var.backup.sidecar_memory_request } }
        }
        pluginConfiguration = {
          name = "barman-cloud.cloudnative-pg.io"
        }
        provider = "google"
        google = {
          bucket = var.backup.bucket
          path   = var.backup.path
        }
        secret = {
          create = false
          name   = var.backup.credentials_secret
        }
        scheduledBackups = [{
          name                 = "daily-backup"
          schedule             = var.backup.schedule
          backupOwnerReference = "self"
          method               = "plugin"
          pluginConfiguration = {
            name = "barman-cloud.cloudnative-pg.io"
          }
        }]
      }
    })]
  )
}

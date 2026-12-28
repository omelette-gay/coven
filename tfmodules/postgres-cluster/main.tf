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

  # The ClusterImageCatalog the cnpg module makes (see ADR 009), which the bootstrap stack installs before any database
  image_catalog = "postgresql"

  backup_path = coalesce(var.backup_path, "/cnpg/${var.namespace}/")

  # An upgrade to a new major starts a new database system, whose WAL would overwrite the old one's in the same archive,
  # so each major archives under its own name (see docs/backups-and-recovery.md)
  backup_server_name = "${local.cluster_name}-pg${var.postgresql_major}"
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
          additionalLabels = var.preferred_zone == null ? {} : { "coven.omelette.gay/preferred-zone" = var.preferred_zone }
          instances        = var.instances
          # Never two instances on the same node. Setting affinity replaces the chart's, whose topologyKey is the zone
          affinity = {
            topologyKey         = "kubernetes.io/hostname"
            podAntiAffinityType = "required"
            tolerations         = var.tolerations
          }
          resources = { requests = { cpu = var.cpu_request, memory = var.memory_request } }
          imageCatalogRef = {
            kind = "ClusterImageCatalog"
            name = local.image_catalog
          }
          initdb = merge(
            { database = var.database },
            var.owner == null ? {} : { owner = var.owner },
          )
          monitoring = {
            enabled = true
            # CNPGClusterHAWarning fires whenever there are fewer than 2 standbys, so with fewer than 3 instances it
            # never stops. It comes back if the cluster is given 3 or more. CNPGClusterHACritical still fires if
            # there's no standby, except with a single instance (the testlab), which never has one.
            # CNPGClusterHighReplicationLag has the same expression as CNPGClusterPhysicalReplicationLagWarning, and
            # the logical replication rules have nothing to watch, as we have no subscriptions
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
                var.instances < 2 ? ["CNPGClusterHACritical"] : [],
              )
            }
          }
        },
        var.storage_size == null ? {} : { storage = { size = var.storage_size } },
        length(var.postgresql_parameters) == 0 ? {} : { postgresql = { parameters = var.postgresql_parameters } },
      )
    })],
    # with no backup bucket (the testlab), the database isn't backed up
    var.backup_bucket == null ? [] : [yamlencode({
      cluster = {
        plugins = [{
          name = "barman-cloud.cloudnative-pg.io"
          parameters = {
            serverName = local.backup_server_name
          }
        }]
      }
      backups = {
        enabled = true
        method  = "plugin"
        # The Barman Cloud plugin's sidecar in each instance pod, which uses more during backups
        instanceSidecarConfiguration = {
          resources = { requests = { cpu = "10m", memory = var.backup_sidecar_memory_request } }
        }
        pluginConfiguration = {
          name = "barman-cloud.cloudnative-pg.io"
        }
        provider = "google"
        google = {
          bucket = var.backup_bucket
          path   = local.backup_path
        }
        secret = {
          create = false
          name   = var.backup_credentials_secret
        }
        scheduledBackups = [{
          name                 = "daily-backup"
          schedule             = var.backup_schedule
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

# Restores the newest backup into a scratch cluster every week, to check that it works
module "restore_test" {
  source = "../postgres-restore-test"
  count  = var.backup_bucket != null ? 1 : 0

  # The backups' folder names each database once, where a namespace like monitoring wouldn't say which it is
  name                  = basename(local.backup_path)
  live_namespace        = var.namespace
  live_cluster_name     = local.cluster_name
  postgresql_major      = var.postgresql_major
  postgresql_parameters = var.postgresql_parameters
  backup_bucket         = var.backup_bucket
  backup_path           = local.backup_path
  backup_server_name    = local.backup_server_name
  credentials_secret    = var.restore_test_credentials_secret
  schedule              = var.restore_test_schedule
  # The cluster chart's default is 8Gi
  storage_size = coalesce(var.storage_size, "8Gi")
  zone         = var.restore_test_zone
  tolerations  = var.tolerations
}

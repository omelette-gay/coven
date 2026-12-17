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
  # Drop high-cardinality histograms we don't use from the k3s components' metrics. k3s runs the API server, scheduler,
  # controller manager and kube-proxy in one process, so the kubelet and API server scrapes already pick up everything
  # (see ADR 012). These drops cut the remaining duplicates within each scrape.
  k3s_metric_drops = [
    for regex in [
      "(apiserver_request_duration_seconds_bucket|apiserver_request_body_size_bytes_bucket|apiserver_response_sizes_bucket|apiserver_watch_events_sizes_bucket|apiserver_request_sli_duration_seconds_bucket)",
      "(apiserver_watch_events_dispatch_duration_seconds_bucket|apiserver_watch_list_duration_seconds_bucket|apiserver_storage_list_duration_seconds_bucket)",
      "(apiserver_watch_cache_read_wait_seconds_bucket|apiserver_watch_cache_initialization_duration_seconds_bucket)",
      "etcd_request_duration_seconds_bucket",
      "(scheduler_plugin_execution_duration_seconds_bucket)",
      "(workqueue_work_duration_seconds_bucket)",
    ] : { action = "drop", regex = regex, sourceLabels = ["__name__"] }
  ]

  # The k3s components that kube-prometheus-stack scrapes. k3s runs the API server, scheduler, controller manager and
  # kube-proxy in one process (https://github.com/k3s-io/k3s/issues/3619#issuecomment-1991598167), so they all expose
  # the same metrics. We scrape them once through the API server job, plus the kubelet for its own metrics (cAdvisor,
  # probes, resource) and CoreDNS which runs as a separate pod. The scheduler, controller manager and kube-proxy
  # scrapes are disabled to avoid storing each metric five times. See ADR 012.
  k3s_components = {
    kubeApiServer = {
      serviceMonitor = { metricRelabelings = local.k3s_metric_drops }
    }
    kubelet = {
      serviceMonitor = {
        cAdvisorRelabelings = [
          { action = "replace", sourceLabels = ["__metrics_path__"], targetLabel = "metrics_path" },
          { action = "replace", targetLabel = "instance", sourceLabels = ["node"] },
        ]
        relabelings = [
          { action = "replace", sourceLabels = ["__metrics_path__"], targetLabel = "metrics_path" },
        ]
        metricRelabelings = local.k3s_metric_drops
      }
    }
    kubeControllerManager = { enabled = false }
    kubeScheduler         = { enabled = false }
    kubeProxy             = { enabled = false }
    coreDns = {
      serviceMonitor = { metricRelabelings = local.k3s_metric_drops }
    }
    kubeDns = {
      serviceMonitor = { metricRelabelings = local.k3s_metric_drops }
    }
  }

  # Keeps Prometheus, Alertmanager and helm-exporter on the nodes with these labels, if any (see required_node_labels)
  node_affinity = length(var.required_node_labels) > 0 ? {
    nodeAffinity = {
      requiredDuringSchedulingIgnoredDuringExecution = {
        nodeSelectorTerms = [{
          matchExpressions = [for key, value in var.required_node_labels : { key = key, operator = "In", values = [value] }]
        }]
      }
    }
  } : null
  placement = local.node_affinity == null ? {} : {
    prometheus   = { prometheusSpec = { affinity = local.node_affinity } }
    alertmanager = { alertmanagerSpec = { affinity = local.node_affinity } }
  }

  # The config reloader setting covers both Prometheus's and Alertmanager's
  resources = {
    prometheus   = { prometheusSpec = { resources = { requests = { cpu = "70m", memory = var.prometheus_memory_request } } } }
    alertmanager = { alertmanagerSpec = { resources = { requests = { cpu = "10m", memory = "64Mi" } } } }
    prometheusOperator = {
      resources                = { requests = { cpu = "10m", memory = "80Mi" } }
      prometheusConfigReloader = { resources = { requests = { cpu = "10m", memory = "48Mi" } } }
    }
    grafana            = { resources = { requests = { cpu = "20m", memory = var.grafana_memory_request } } }
    kube-state-metrics = { resources = { requests = { cpu = "20m", memory = "360Mi" } } }
    prometheus-node-exporter = {
      resources     = { requests = { cpu = "10m", memory = "128Mi" } }
      kubeRBACProxy = { resources = { requests = { cpu = "10m", memory = "80Mi" } } }
    }
  }

  # Our own alert rules, one file per group in values/alerts/, named after the file. Rendered as templates so that
  # dashboard_url annotations can use ${grafana_host}
  alert_rules = {
    for file in fileset("${path.module}/values/alerts", "*.yaml") :
    trimsuffix(file, ".yaml") => yamldecode(templatefile("${path.module}/values/alerts/${file}", { grafana_host = var.grafana_host }))
  }

  # Grafana dashboards to download, grouped into files in values/dashboards/, each named after its file
  dashboards = {
    for file in fileset("${path.module}/values/dashboards", "*.yaml") :
    trimsuffix(file, ".yaml") => yamldecode(file("${path.module}/values/dashboards/${file}"))
  }

  # Grafana loads each file's dashboards through a provider of its own. They all go in Grafana's General folder.
  dashboard_providers = {
    "dashboardproviders.yaml" = {
      apiVersion = 1
      providers = [
        for group in sort(keys(local.dashboards)) : {
          name            = group
          orgId           = 1
          folder          = ""
          type            = "file"
          disableDeletion = false
          editable        = true
          options         = { path = "/var/lib/grafana/dashboards/${group}" }
        }
      ]
    }
  }
}

locals {
  # Grafana's PostgreSQL major version. Changing it upgrades the database in place, with downtime: read "Major upgrades"
  # in docs/backups-and-recovery.md first
  grafana_postgresql_major = "18"

  # The cluster chart names the database cluster <release>-cluster, and its app Secret <release>-cluster-app
  grafana_db_release = "grafana-db"
  grafana_db_host    = "${local.grafana_db_release}-cluster-rw"
  grafana_db_secret  = "${local.grafana_db_release}-cluster-app"
}

# Grafana's database, so that its pod doesn't hold a ReadWriteOnce volume and a deploy can start the new pod before the
# old one stops. Backups go to GCS with the service account key platform syncs from Vault, so on a fresh cluster they
# fail until platform has been applied. Without a backup_bucket there are no backups.
resource "helm_release" "grafana_db" {
  name        = local.grafana_db_release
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
      # Grafana's major version, with its image from the shared catalog (see ADR 009). Changing the major upgrades the
      # database in place
      version = { postgresql = local.grafana_postgresql_major }
      cluster = {
        instances = var.postgresql_instances
        resources = { requests = { cpu = "10m", memory = "128Mi" } }
        imageCatalogRef = {
          kind = "ClusterImageCatalog"
          name = var.postgresql_image_catalog
        }
        initdb = {
          database = "grafana"
        }
        monitoring = {
          enabled = true
          # CNPGClusterHAWarning fires whenever there are fewer than 2 standbys, so with fewer than 3 instances it
          # never stops. It comes back if the cluster is given 3 or more. CNPGClusterHACritical still fires if there's
          # no standby. CNPGClusterHighReplicationLag has the same expression as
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
              var.postgresql_instances < 3 ? ["CNPGClusterHAWarning"] : [],
            )
          }
        }
      }
    })],
    # with no backup bucket (the testlab), the database isn't backed up
    var.backup_bucket == null ? [] : [yamlencode({
      cluster = {
        plugins = [{
          name = "barman-cloud.cloudnative-pg.io"
          parameters = {
            # An upgrade to a new major starts a new database system, whose WAL would overwrite the old one's in the same
            # archive, so each major archives under its own name (see docs/backups-and-recovery.md)
            serverName = "${local.grafana_db_release}-cluster-pg${local.grafana_postgresql_major}"
          }
        }]
      }
      backups = {
        enabled = true
        method  = "plugin"
        # The Barman Cloud plugin's sidecar in each instance pod, which uses more during backups
        instanceSidecarConfiguration = { resources = { requests = { cpu = "10m", memory = "48Mi" } } }
        pluginConfiguration = {
          name = "barman-cloud.cloudnative-pg.io"
        }
        provider = "google"
        google = {
          bucket = var.backup_bucket
          path   = "/cnpg/grafana/"
        }
        secret = {
          name   = var.backup_credentials_secret
          create = false
        }
        scheduledBackups = [{
          name                 = "daily-backup"
          schedule             = "0 0 10,22 * * *"
          backupOwnerReference = "self"
          method               = "plugin"
          pluginConfiguration = {
            name = "barman-cloud.cloudnative-pg.io"
          }
        }]
      }
    })],
  )
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "kube-prometheus"
  namespace  = var.namespace
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  # Keep the Prometheus Operator CRDs in step with this (see the README)
  version     = "96.0.0"
  atomic      = true
  wait        = true
  timeout     = 900
  max_history = 10

  # Helm merges these in order. None of them set the same keys (some share a parent, such as the Grafana file, the
  # dashboards and the resources all being under grafana, but they set different keys in it).
  values = [
    # the CRDs are installed separately, before Longhorn, which needs them (see the README)
    yamlencode({ crds = { enabled = false } }),
    templatefile("${path.module}/values/grafana.yaml.tftpl", {
      grafana_host           = var.grafana_host
      cluster_issuer         = var.cluster_issuer
      keycloak_realm_url     = var.keycloak_realm_url
      insecure_tls           = var.insecure_tls
      smtp_relay             = "${var.smtp_host}:${var.smtp_port}"
      oauth_secret           = var.grafana_oauth_secret
      discord_webhook_secret = var.discord_webhook_secret
      cluster_domain         = var.cluster_domain
      host_aliases           = var.host_aliases
      db_host                = local.grafana_db_host
      db_secret              = local.grafana_db_secret
    }),
    file("${path.module}/values/prometheus.yaml"),
    yamlencode(local.k3s_components),
    file("${path.module}/values/node-exporter.yaml"),
    templatefile("${path.module}/values/alertmanager.yaml.tftpl", {
      smtp_relay     = "${var.smtp_host}:${var.smtp_port}"
      cluster_domain = var.cluster_domain
    }),
    file("${path.module}/values/kube-state-metrics.yaml"),
    yamlencode({ additionalPrometheusRulesMap = local.alert_rules }),
    yamlencode(local.resources),
    yamlencode(local.placement),
    yamlencode({ grafana = { dashboards = local.dashboards, dashboardProviders = local.dashboard_providers } }),
  ]

  # Grafana needs its database to start
  depends_on = [helm_release.grafana_db]
}

# Probes our sites over HTTPS, from blackbox Probe resources (see local.blackbox_prober in the platform stack)
resource "helm_release" "blackbox_exporter" {
  name        = "blackbox-exporter"
  namespace   = var.namespace
  repository  = "https://prometheus-community.github.io/helm-charts"
  chart       = "prometheus-blackbox-exporter"
  version     = "12.1.1"
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode({
    serviceMonitor = {
      enabled     = true
      selfMonitor = { enabled = true }
    }
    resources = { requests = { cpu = "10m", memory = "80Mi" } }
  })]
}

# Reports the state of every Helm release, for the Helm* alerts
resource "helm_release" "helm_exporter" {
  name        = "helm-exporter"
  namespace   = var.namespace
  repository  = "https://shanestarcher.com/helm-charts"
  chart       = "helm-exporter"
  version     = "1.4.0+e2eee28"
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode(merge({
    serviceMonitor   = { create = true }
    grafanaDashboard = { enabled = true }
    resources        = { requests = { cpu = "200m", memory = "416Mi" } }
  }, local.node_affinity != null ? { affinity = local.node_affinity } : {}))]
}

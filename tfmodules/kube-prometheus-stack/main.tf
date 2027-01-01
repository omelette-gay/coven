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

  # Apps' deploy roles can create every kind of monitoring resource, so only use these from our own namespace, as they can
  # affect others. Apps' monitors, probes and rules still work.
  own_namespace_only = {
    prometheusOperator = {
      prometheusInstanceNamespaces   = [var.namespace]
      alertmanagerInstanceNamespaces = [var.namespace]
      alertmanagerConfigNamespaces   = [var.namespace]
      thanosRulerInstanceNamespaces  = [var.namespace]
    }
    prometheus = {
      prometheusSpec = {
        scrapeConfigNamespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = var.namespace } }
      }
    }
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
  # dashboard_url annotations can use ${grafana_host}. The backup rules are only for clusters that back up.
  alert_rules = {
    for file in fileset("${path.module}/values/alerts", "*.yaml") :
    trimsuffix(file, ".yaml") => yamldecode(templatefile("${path.module}/values/alerts/${file}", { grafana_host = var.grafana_host }))
    if !contains(["backups.yaml", "k3s-datastore-backup.yaml"], file) || var.backup_bucket != null
  }

  # Alert chains, one file per chain in values/chains/, named after the file. A chain is a cause and the alerts it
  # causes. Its causes and the alerts in grouped are sent to Discord together, cause first (the platform stack's
  # AlertmanagerConfig routes anything with a chain label that way). While a cause fires, the alerts in each of
  # inhibits are inhibited, where they have the same values of the labels in scope (or always, with no scope). An entry
  # in causes or grouped is an alert name, or { alert = name, labels = { label = value } } for that alert only where it
  # has those labels. An alert can only have one chain label, so it can only be in one chain's causes or grouped (see
  # the precondition on the release below): inhibit it instead. ADR 014 says what a chain may inhibit.
  alert_chains = {
    for file in fileset("${path.module}/values/chains", "*.yaml") :
    trimsuffix(file, ".yaml") => yamldecode(file("${path.module}/values/chains/${file}"))
  }

  alert_chain_members = flatten([
    for name, chain in local.alert_chains : [
      for entry in concat(
        [for cause in chain.causes : { entry = cause, cause = true }],
        [for alert in try(chain.grouped, []) : { entry = alert, cause = false }],
        ) : {
        chain  = name
        cause  = entry.cause
        alert  = try(entry.entry.alert, entry.entry)
        labels = try(entry.entry.labels, {})
      }
    ]
  ])

  # Labels added to alerts as Prometheus sends them to Alertmanager, so that a cause can be matched up with the alerts
  # it causes, without forking upstream rules. They don't show in promtool tests, or in Prometheus's own ALERTS series.
  alert_relabelling = concat(
    # location: the site, from the node name (grimhilde.gs.omelette.gay is in gs), unless the rule set one
    [{
      source_labels = ["location", "node"]
      separator     = ";"
      regex         = ";[^.]+\\.([^.]+)\\..+"
      target_label  = "location"
      replacement   = "$1"
    }],
    # part_of: the app an alert is about, for scoping chains to an app (docs/deploying-apps.md). Probes and metrics
    # can carry it; Grafana's database alerts get it here, as they share the monitoring namespace with Loki and
    # Prometheus. Otherwise it's the namespace, which is the app's name wherever a namespace holds one app
    [
      {
        source_labels = ["namespace", "cnpg_cluster"]
        separator     = ";"
        regex         = "${var.namespace};${module.grafana_db.cluster_name}"
        target_label  = "part_of"
        replacement   = local.grafana_part_of
      },
      {
        source_labels = ["part_of", "namespace"]
        separator     = ";"
        regex         = ";(.+)"
        target_label  = "part_of"
        replacement   = "$1"
      },
    ],
    # family: the alert's name without Warning or Critical, so the severity ladder covers CNPG's pairs of alerts at
    # two severities (such as CNPGClusterLowDiskSpaceWarning and CNPGClusterLowDiskSpaceCritical). Otherwise it's the
    # alert's name
    [
      {
        source_labels = ["alertname"]
        regex         = "(CNPG.+)(Warning|Critical)"
        target_label  = "family"
        replacement   = "$1"
      },
      {
        source_labels = ["family", "alertname"]
        separator     = ";"
        regex         = ";(.+)"
        target_label  = "family"
        replacement   = "$1"
      },
    ],
    flatten([
      for member in local.alert_chain_members : [
        for label, value in merge({ chain = member.chain }, member.cause ? { chain_role = "cause" } : {}) : {
          source_labels = concat(["alertname"], sort(keys(member.labels)))
          separator     = ";"
          regex         = join(";", concat([member.alert], [for key in sort(keys(member.labels)) : member.labels[key]]))
          target_label  = label
          replacement   = value
        }
      ]
    ]),
  )

  alert_chain_inhibit_rules = flatten([
    for name, chain in local.alert_chains : [
      for inhibit in try(chain.inhibits, []) : merge(
        {
          source_matchers = ["chain = \"${name}\"", "chain_role = \"cause\""]
          target_matchers = ["alertname =~ \"${join("|", inhibit.alerts)}\""]
        },
        can(inhibit.scope) ? { equal = inhibit.scope } : {},
      )
    ]
  ])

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

  # Grafana's app.kubernetes.io/part-of, on its pods and database and in its alerts' part_of
  grafana_part_of   = "grafana"
  grafana_db_host   = "${local.grafana_db_release}-cluster-rw"
  grafana_db_secret = "${local.grafana_db_release}-cluster-app"
}

# Grafana's database, so that its pod doesn't hold a ReadWriteOnce volume and a deploy can start the new pod before the
# old one stops. Backups go to GCS with the service account key platform syncs from Vault, so on a fresh cluster they
# fail until platform has been applied. Without a backup_bucket there are no backups.
module "grafana_db" {
  source = "../postgres-cluster"

  name             = local.grafana_db_release
  namespace        = var.namespace
  database         = "grafana"
  postgresql_major = local.grafana_postgresql_major
  instances        = var.postgresql_instances
  preferred_zone   = var.postgresql_preferred_zone
  tolerations      = var.postgresql_tolerations
  cpu_request      = "10m"
  memory_request   = "128Mi"

  # with no backup bucket (the testlab), the database isn't backed up
  backup_bucket = var.backup_bucket
  # the folder its credentials, made in the platform stack, are limited to
  backup_path                     = "/cnpg/grafana/"
  backup_credentials_secret       = var.backup_credentials_secret
  backup_schedule                 = "0 0 10,22 * * *"
  restore_test_credentials_secret = var.restore_test_credentials_secret
  restore_test_schedule           = "0 1 * * 6"
  restore_test_zone               = var.postgresql_restore_test_zone
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "kube-prometheus"
  namespace  = var.namespace
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  # Keep the Prometheus Operator CRDs in step with this (see the README)
  version     = "96.9.5"
  atomic      = true
  wait        = true
  timeout     = 900
  max_history = 10

  # Helm merges these in order. None of them set the same keys (some share a parent, such as the Grafana file, the
  # dashboards and the resources all being under grafana, but they set different keys in it).
  values = [
    # the CRDs are installed separately, before Longhorn, which needs them (see the README)
    yamlencode({ crds = { enabled = false } }),
    # lets apps' deploy roles manage their own probes, monitors and rules (see docs/deploying-apps.md)
    yamlencode({ global = { rbac = { createAggregateClusterRoles = true } } }),
    yamlencode({ grafana = { podLabels = { "app.kubernetes.io/part-of" = local.grafana_part_of } } }),
    templatefile("${path.module}/values/grafana.yaml.tftpl", {
      grafana_host           = var.grafana_host
      cluster_issuer         = var.cluster_issuer
      keycloak_realm_url     = var.keycloak_realm_url
      insecure_tls           = var.insecure_tls
      smtp_relay             = "${var.smtp_host}:${var.smtp_port}"
      oauth_secret           = var.grafana_oauth_secret
      discord_webhook_secret = var.discord_webhook_secret
      cluster_domain         = var.cluster_domain
      db_host                = local.grafana_db_host
      db_secret              = local.grafana_db_secret
    }),
    file("${path.module}/values/prometheus.yaml"),
    yamlencode(local.own_namespace_only),
    yamlencode({ prometheus = { prometheusSpec = { additionalAlertRelabelConfigs = local.alert_relabelling } } }),
    yamlencode(local.k3s_components),
    file("${path.module}/values/node-exporter.yaml"),
    templatefile("${path.module}/values/alertmanager.yaml.tftpl", {
      smtp_relay     = "${var.smtp_host}:${var.smtp_port}"
      cluster_domain = var.cluster_domain
      chain_rules    = local.alert_chain_inhibit_rules
    }),
    file("${path.module}/values/kube-state-metrics.yaml"),
    yamlencode({ additionalPrometheusRulesMap = local.alert_rules }),
    yamlencode(local.resources),
    yamlencode(local.placement),
    yamlencode({ grafana = { dashboards = local.dashboards, dashboardProviders = local.dashboard_providers } }),
  ]

  # Grafana needs its database to start
  depends_on = [module.grafana_db]

  lifecycle {
    precondition {
      condition = length(local.alert_chain_members) == length(distinct([
        for member in local.alert_chain_members : join(";", concat([member.alert], [for key in sort(keys(member.labels)) : "${key}=${member.labels[key]}"]))
      ]))
      error_message = "An alert is in more than one alert chain's causes or grouped (values/chains/), but it can only have one chain label. Inhibit it in the other chains instead."
    }
  }
}

# Probes our sites over HTTPS, from blackbox Probe resources (see local.blackbox_prober in the platform stack)
resource "helm_release" "blackbox_exporter" {
  name        = "blackbox-exporter"
  namespace   = var.namespace
  repository  = "https://prometheus-community.github.io/helm-charts"
  chart       = "prometheus-blackbox-exporter"
  version     = "13.0.0"
  atomic      = true
  wait        = true
  max_history = 10

  values = [yamlencode(merge({
    serviceMonitor = {
      enabled     = true
      selfMonitor = { enabled = true }
    }
    resources = { requests = { cpu = "10m", memory = "80Mi" } }
    }, var.insecure_tls ? {
    # Merged into the chart's own http_2xx module
    config = { modules = { http_2xx = { http = { tls_config = { insecure_skip_verify = true } } } } }
  } : {}))]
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

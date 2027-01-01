terraform {
  required_version = ">= 1.9.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.2.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# Loki keeps logs in a RustFS object store. Its volume isn't backed up, as losing logs is acceptable.
module "object_store" {
  source = "../object-store"

  name         = "loki"
  namespace    = var.namespace
  storage_size = var.storage_size
  buckets      = ["loki-chunks", "loki-admin"]

  memory_request       = var.object_store_memory_request
  cpu_request          = "200m"
  required_node_labels = var.required_node_labels

  vault_kv_mountpoint           = var.vault_kv_mountpoint
  vault_kubernetes_auth_backend = var.vault_kubernetes_auth_backend
}

# Keeps Loki, its gateway and its caches on the nodes with these labels, if any (see required_node_labels). Helm merges
# this into the chart's and the values file's affinities, so their pod anti-affinities stay. Loki's canary runs on every
# node, as Alloy does.
locals {
  node_affinity = {
    nodeAffinity = {
      requiredDuringSchedulingIgnoredDuringExecution = {
        nodeSelectorTerms = [{
          matchExpressions = [for key, value in var.required_node_labels : { key = key, operator = "In", values = [value] }]
        }]
      }
    }
  }
  loki_placement = length(var.required_node_labels) == 0 ? {} : {
    for component in ["singleBinary", "gateway", "chunksCache", "resultsCache"] : component => { affinity = local.node_affinity }
  }
}

resource "helm_release" "loki" {
  name        = "loki"
  namespace   = var.namespace
  repository  = "https://grafana-community.github.io/helm-charts"
  chart       = "loki"
  version     = "22.6.1"
  atomic      = true
  wait        = true
  timeout     = 600
  max_history = 10

  values = [
    templatefile("${path.module}/values/loki.yaml.tftpl", {
      object_store_secret   = module.object_store.credentials_secret_name
      object_store_endpoint = module.object_store.endpoint
      chunks_cache_memory   = var.chunks_cache_memory
    }),
    # The caches' memcached containers are sized by allocatedMemory in the values file. memcachedExporter covers both
    # caches' exporters
    yamlencode({
      singleBinary = { resources = { requests = { cpu = "20m", memory = var.loki_memory_request } } }
      sidecar      = { resources = { requests = { cpu = "10m", memory = "112Mi" } } }
      lokiCanary = {
        resources   = { requests = { cpu = "10m", memory = "80Mi" } }
        tolerations = var.tolerations
      }
      memcachedExporter = { resources = { requests = { cpu = "10m", memory = "32Mi" } } }
      gateway = {
        resources = { requests = { cpu = "10m", memory = "32Mi" } }
        metrics   = { resources = { requests = { cpu = "10m", memory = "48Mi" } } }
      }
    }),
    yamlencode(local.loki_placement),
  ]
}

locals {
  loki_pod_labels = {
    "app.kubernetes.io/name"     = "loki"
    "app.kubernetes.io/instance" = "loki"
  }
}

# Only lets in what uses Loki. The ports are named, as each of Loki's components has its own numbers.
#
# We don't use the chart's own policies (networkPolicy.enabled) because they also limit egress to this namespace and DNS.
# That stops the rules sidecar reaching the Kubernetes API, so Loki never becomes ready. They'd also let in every pod in
# the namespace
resource "kubernetes_network_policy_v1" "loki" {
  metadata {
    name      = "loki"
    namespace = var.namespace
  }

  spec {
    # Loki, its gateway, its caches and its canary
    pod_selector {
      match_labels = local.loki_pod_labels
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        pod_selector {
          match_labels = local.loki_pod_labels
        }
      }
    }

    # Only the gateway has this port
    ingress {
      from {
        pod_selector {
          match_expressions {
            key      = "app.kubernetes.io/name"
            operator = "In"
            values   = ["alloy", "grafana"]
          }
        }
      }
      ports {
        port     = "http"
        protocol = "TCP"
      }
    }

    ingress {
      from {
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "prometheus" }
        }
      }
      ports {
        port     = "http-metrics"
        protocol = "TCP"
      }
    }
  }
}

# Our LogQL alert rules, one file per group in values/rules/. Loki's sidecar picks them up, so they need no restart
resource "kubernetes_config_map_v1" "loki_alert_rules" {
  metadata {
    name      = "loki-alert-rules"
    namespace = var.namespace
    labels = {
      loki_rule = "1"
    }
  }

  data = {
    for file in fileset("${path.module}/values/rules", "*.yaml") : file => file("${path.module}/values/rules/${file}")
  }
}

# Adds Loki to Grafana, through Grafana's sidecar
resource "kubernetes_config_map_v1" "loki_data_source" {
  metadata {
    name      = "loki-data-source"
    namespace = var.namespace
    labels = {
      grafana_datasource = "1"
    }
  }

  data = {
    "loki-stack-datasource.yaml" = chomp(<<-EOT
      apiVersion: 1
      datasources:
        - name: Loki
          type: loki
          access: proxy
          url: http://loki-gateway
          version: 1
    EOT
    )
  }
}

# Visitors, page views and hits per site, from Traefik's access logs (see docs/https.md). Grafana's dashboard sidecar
# picks it up, so it needs no restart.
resource "kubernetes_config_map_v1" "web_traffic_dashboard" {
  metadata {
    name      = "web-traffic-dashboard"
    namespace = var.namespace
    labels = {
      grafana_dashboard = "1"
    }
  }

  data = {
    "web-traffic.json" = file("${path.module}/dashboards/web-traffic.json")
  }
}

# Who or what changed things in the cluster, and denied requests, from the API server's audit log (see
# roles/omelette.k3s-audit-log). Picked up by Grafana's dashboard sidecar like the one above.
resource "kubernetes_config_map_v1" "kubernetes_audit_dashboard" {
  metadata {
    name      = "kubernetes-audit-dashboard"
    namespace = var.namespace
    labels = {
      grafana_dashboard = "1"
    }
  }

  data = {
    "kubernetes-audit.json" = file("${path.module}/dashboards/kubernetes-audit.json")
  }
}

# Runs on every node, sending pods' logs, the systemd journal, Kubernetes events and the API server's audit log to Loki
resource "helm_release" "alloy" {
  name        = "alloy"
  namespace   = var.namespace
  repository  = "https://grafana.github.io/helm-charts"
  chart       = "alloy"
  version     = "1.17.0"
  atomic      = true
  wait        = true
  max_history = 10

  values = [
    file("${path.module}/values/alloy.yaml"),
    yamlencode({
      alloy          = { resources = { requests = { cpu = "25m", memory = var.alloy_memory_request } } }
      configReloader = { resources = { requests = { cpu = "10m", memory = "64Mi" } } }
      controller     = { tolerations = var.tolerations }
    }),
  ]

  depends_on = [helm_release.loki]
}

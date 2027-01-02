# Traefik is installed by k3s, whose CRDs exist before this stack is applied, so these can use kubernetes_manifest.

# Traefik's metrics. Don't add plugins: Traefik downloads them every time it starts, and if that fails it turns them off
# until the pod restarts and drops every route that uses one (issue #141). Use the traefik-block-path module to hide paths.
resource "kubernetes_manifest" "traefik_config" {
  manifest = {
    apiVersion = "helm.cattle.io/v1"
    kind       = "HelmChartConfig"
    metadata = {
      name      = "traefik"
      namespace = "kube-system"
    }
    spec = {
      # chomp keeps the text exactly as Ansible wrote it, so Traefik isn't redeployed
      valuesContent = chomp(<<-EOT
        additionalArguments:
          - "--api.dashboard=true"
          - "--api.insecure=true"
          - "--providers.kubernetesingress.allowemptyservices=true"

        metrics:
          prometheus:
            enabled: true
            serviceMonitor:
              enabled: true

        # Traefik's own logs and its access logs, both as JSON on stdout. Alloy sends them to Loki and labels the access
        # logs log_type="access". Keep the user agent and referrer (to tell visitors from bots and see where they came
        # from) and the response's content type (to tell page views from assets), and drop the other headers, which
        # include cookies and Authorization. Query parameters are dropped from the path too: they can carry one-time
        # tokens, and would split one page into many in top-pages queries.
        log:
          format: json
        accessLog:
          enabled: true
          format: json
          fields:
            headers:
              defaultMode: drop
              names:
                User-Agent: keep
                Referer: keep
                Content-Type: keep
            queryParameters:
              defaultMode: drop

        # Redirect everything on port 80 to HTTPS. That includes Let's Encrypt's challenges, which follow redirects and
        # ignore the certificate
        ports:
          web:
            http:
              redirections:
                entryPoint:
                  to: websecure
                  scheme: https
                  permanent: true

        # Keep clients' real IP addresses, so apps see them in X-Forwarded-For. With the default (Cluster), kube-proxy
        # rewrites the source address on the way to Traefik. Local only sends traffic to a Traefik pod on the node it
        # arrived at, so Traefik must run where ServiceLB does (only strix on coven).
        service:
          spec:
            externalTrafficPolicy: Local
        nodeSelector:
          svccontroller.k3s.cattle.io/enablelb: "true"

        resources:
          requests:
            cpu: 10m
            memory: 240Mi
      EOT
      )
    }
  }
}

# Leaves out the dashboard's port, which we only use through `kubectl port-forward`. kube-system has no default deny (ADR
# 017), so everything else here stays open
resource "kubernetes_network_policy_v1" "traefik" {
  metadata {
    name      = "traefik"
    namespace = "kube-system"
  }

  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "traefik" }
    }
    policy_types = ["Ingress"]

    ingress {
      dynamic "ports" {
        for_each = ["web", "websecure", "metrics"]
        content {
          port     = ports.value
          protocol = "TCP"
        }
      }
    }
  }
}

# The ports Traefik's Service can use on the node. k3s creates the namespace, so this only adds the annotation
resource "kubernetes_annotations" "kube_system_allowed_ports" {
  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = "kube-system"
  }
  annotations = {
    "omelette.gay/allowed-ports" = "80/TCP,443/TCP"
  }
  # Without its own name, this and the pod-security module's labels would each remove the other's changes
  field_manager = "Terraform-allowed-ports"
}

# Adds Traefik's HTTP routing resources to the built-in admin role, which apps' deploy roles use (see
# docs/deploying-apps.md). TLSOptions and TLSStores are left out, as one named "default" applies to the whole cluster, and
# so are TraefikServices, which could use Traefik's internal services.
resource "kubernetes_cluster_role_v1" "traefik_admin" {
  metadata {
    name   = "traefik-admin"
    labels = { "rbac.authorization.k8s.io/aggregate-to-admin" = "true" }
  }

  rule {
    api_groups = ["traefik.io"]
    resources  = ["ingressroutes", "middlewares", "serverstransports"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete", "deletecollection"]
  }
}

# Where the tests that PostgreSQL backups can be restored run. Each database's comes from the postgres-restore-test
# module, usually through postgres-cluster: this is what they share. They have a namespace of their own because they can
# delete any CNPG cluster in it. A cluster can use any Secret in its namespace, so the tests can read each other's
# read-only backup credentials: the namespace is the boundary, and nothing else should run in it.

locals {
  # The postgres-restore-test module, PostgresRestoreTestOverdue (in the kube-prometheus-stack module) and
  # plays/rolling-reboot.yml refer to this namespace by name
  restore_test = "postgres-restore-test"
}

module "restore_test_namespace" {
  source = "../namespace"

  name                 = local.restore_test
  pod_security         = "restricted"
  default_deny_ingress = false
}

moved {
  from = kubernetes_namespace_v1.restore_test
  to   = module.restore_test_namespace.kubernetes_namespace_v1.this
}

# The restored data is real, so only the tests and the CNPG operator can reach it
resource "kubernetes_network_policy_v1" "restored_databases" {
  metadata {
    name      = "restored-databases"
    namespace = module.restore_test_namespace.name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]

    ingress {
      from {
        pod_selector {
          # The tests' own pods, labelled by the postgres-restore-test module's chart
          match_labels = { "app.kubernetes.io/name" = "postgres-restore-test" }
        }
      }
      ports {
        port     = "5432"
        protocol = "TCP"
      }
    }

    # The operator checks on each instance through its status port
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = module.namespace.name }
        }
      }
      ports {
        port     = "8000"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_service_account_v1" "restore_test" {
  metadata {
    name      = local.restore_test
    namespace = module.restore_test_namespace.name
  }
}

resource "kubernetes_role_v1" "restore_test" {
  metadata {
    name      = local.restore_test
    namespace = module.restore_test_namespace.name
  }

  rule {
    api_groups = ["postgresql.cnpg.io"]
    resources  = ["clusters"]
    verbs      = ["get", "create", "delete"]
  }
  # The restored databases' passwords
  rule {
    api_groups = [""]
    resources  = ["secrets"]
    verbs      = ["create"]
  }
}

resource "kubernetes_role_binding_v1" "restore_test" {
  metadata {
    name      = local.restore_test
    namespace = module.restore_test_namespace.name
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.restore_test.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.restore_test.metadata[0].name
    namespace = kubernetes_service_account_v1.restore_test.metadata[0].namespace
  }
}

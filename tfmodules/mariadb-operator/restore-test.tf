# Where the tests that MariaDB backups can be restored run. Each database's comes from the mariadb-restore-test module:
# this is what they share. They have a namespace of their own because they can delete any MariaDB in it. A MariaDB can use
# any Secret in its namespace, so the tests can read each other's read-only backup credentials: the namespace is the
# boundary, and nothing else should run in it.

locals {
  # The mariadb-restore-test and backup-credentials modules, and MariaDBRestoreTestOverdue (in the kube-prometheus-stack
  # module), refer to this namespace by name
  restore_test = "mariadb-restore-test"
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

# The restored data is real, so only the tests and the operator can reach it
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
          # The tests' own pods, labelled by the mariadb-restore-test module
          match_labels = { "app.kubernetes.io/name" = "mariadb-restore-test" }
        }
      }
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = module.namespace.name }
        }
      }
      ports {
        port     = "3306"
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
    api_groups = ["k8s.mariadb.com"]
    resources  = ["mariadbs"]
    verbs      = ["get", "create", "delete"]
  }
  # The operator's Job that downloads the backup, to notice when it has failed
  rule {
    api_groups = ["batch"]
    resources  = ["jobs"]
    verbs      = ["get"]
  }
  # The restored databases' volumes, which the operator leaves behind if a restore fails
  rule {
    api_groups = [""]
    resources  = ["persistentvolumeclaims"]
    verbs      = ["get", "delete"]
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

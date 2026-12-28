# What restore.py can do. Kubernetes can't limit what's created by name, but creating something can't replace what's
# already there. Deleting is limited to the scratch names, so a mistake can't delete a live volume.

locals {
  # For what's outside the tests' own namespace
  outside_name = "volume-restore-test-${var.claim_name}"
}

resource "kubernetes_service_account_v1" "restore_test" {
  metadata {
    name      = var.claim_name
    namespace = local.namespace
  }
}

resource "kubernetes_role_v1" "scratch" {
  metadata {
    name      = var.claim_name
    namespace = local.namespace
  }

  rule {
    api_groups = [""]
    resources  = ["pods", "persistentvolumeclaims"]
    verbs      = ["create"]
  }
  rule {
    api_groups     = [""]
    resources      = ["pods", "persistentvolumeclaims"]
    resource_names = [local.scratch_name]
    verbs          = ["get", "delete"]
  }
  rule {
    api_groups     = [""]
    resources      = ["pods/log"]
    resource_names = [local.scratch_name]
    verbs          = ["get"]
  }
}

resource "kubernetes_role_binding_v1" "scratch" {
  metadata {
    name      = var.claim_name
    namespace = local.namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.scratch.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.restore_test.metadata[0].name
    namespace = kubernetes_service_account_v1.restore_test.metadata[0].namespace
  }
}

resource "kubernetes_role_v1" "longhorn" {
  metadata {
    name      = local.outside_name
    namespace = "longhorn-system"
  }

  rule {
    api_groups = ["longhorn.io"]
    resources  = ["backups"]
    verbs      = ["list"]
  }
  rule {
    api_groups = ["longhorn.io"]
    resources  = ["volumes"]
    verbs      = ["create"]
  }
  rule {
    api_groups     = ["longhorn.io"]
    resources      = ["volumes"]
    resource_names = [local.scratch_name]
    verbs          = ["get", "delete"]
  }
}

resource "kubernetes_role_binding_v1" "longhorn" {
  metadata {
    name      = local.outside_name
    namespace = "longhorn-system"
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.longhorn.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.restore_test.metadata[0].name
    namespace = kubernetes_service_account_v1.restore_test.metadata[0].namespace
  }
}

resource "kubernetes_role_v1" "live_claim" {
  metadata {
    name      = local.outside_name
    namespace = var.claim_namespace
  }

  rule {
    api_groups     = [""]
    resources      = ["persistentvolumeclaims"]
    resource_names = [var.claim_name]
    verbs          = ["get"]
  }
}

resource "kubernetes_role_binding_v1" "live_claim" {
  metadata {
    name      = local.outside_name
    namespace = var.claim_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.live_claim.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.restore_test.metadata[0].name
    namespace = kubernetes_service_account_v1.restore_test.metadata[0].namespace
  }
}

# Creating a PV is powerful: see the README
resource "kubernetes_cluster_role_v1" "volumes" {
  metadata {
    name = local.outside_name
  }

  rule {
    api_groups = [""]
    resources  = ["persistentvolumes"]
    verbs      = ["get", "create"]
  }
  rule {
    api_groups     = [""]
    resources      = ["persistentvolumes"]
    resource_names = [local.scratch_name]
    verbs          = ["delete"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "volumes" {
  metadata {
    name = local.outside_name
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.volumes.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.restore_test.metadata[0].name
    namespace = kubernetes_service_account_v1.restore_test.metadata[0].namespace
  }
}

# What restore.py can do. Kubernetes can't limit what's created by name, but creating something can't replace what's
# already there. Deleting is limited to the scratch names, so a mistake can't delete a live volume.

locals {
  service_account = {
    name      = kubernetes_service_account_v1.restore.metadata[0].name
    namespace = kubernetes_service_account_v1.restore.metadata[0].namespace
  }
}

resource "kubernetes_service_account_v1" "restore" {
  metadata {
    name      = "restore"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }
}

resource "kubernetes_role_v1" "scratch" {
  metadata {
    name      = "restore"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }

  rule {
    api_groups = [""]
    resources  = ["pods", "persistentvolumeclaims"]
    verbs      = ["get", "create", "delete"]
  }
  rule {
    api_groups = [""]
    resources  = ["pods/log"]
    verbs      = ["get"]
  }
  # Kubernetes needs this to make the Job the owner of the claim and the pod
  rule {
    api_groups = ["batch"]
    resources  = ["jobs/finalizers"]
    verbs      = ["update"]
  }
}

resource "kubernetes_role_binding_v1" "scratch" {
  metadata {
    name      = "restore"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.scratch.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.service_account.name
    namespace = local.service_account.namespace
  }
}

resource "kubernetes_role_v1" "longhorn" {
  metadata {
    name      = "volume-restore-test"
    namespace = var.longhorn_namespace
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
    name      = "volume-restore-test"
    namespace = var.longhorn_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.longhorn.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.service_account.name
    namespace = local.service_account.namespace
  }
}

# To find the volume behind Vault's claim, and the image Vault runs
resource "kubernetes_role_v1" "vault" {
  metadata {
    name      = "volume-restore-test"
    namespace = var.vault_namespace
  }

  rule {
    api_groups     = [""]
    resources      = ["persistentvolumeclaims"]
    resource_names = [local.vault_claim]
    verbs          = ["get"]
  }
  rule {
    api_groups     = ["apps"]
    resources      = ["statefulsets"]
    resource_names = [local.vault_stateful_set]
    verbs          = ["get"]
  }
}

resource "kubernetes_role_binding_v1" "vault" {
  metadata {
    name      = "volume-restore-test"
    namespace = var.vault_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.vault.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.service_account.name
    namespace = local.service_account.namespace
  }
}

# Creating a PV is powerful, as one can point at a folder on a node or at any volume. We accept that so the test makes
# its own, as a real restore does
resource "kubernetes_cluster_role_v1" "persistent_volumes" {
  metadata {
    name = "volume-restore-test"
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

resource "kubernetes_cluster_role_binding_v1" "persistent_volumes" {
  metadata {
    name = "volume-restore-test"
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.persistent_volumes.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.service_account.name
    namespace = local.service_account.namespace
  }
}

# Where the tests that volumes' backups can be restored run. Each volume's comes from the volume-restore-test module: this
# is what they share.

module "restore_test_namespace" {
  source = "../namespace"

  # The volume-restore-test module refers to this by name
  name                 = "volume-restore-test"
  pod_security         = "restricted"
  default_deny_ingress = false
}

moved {
  from = kubernetes_namespace_v1.volume_restore_test
  to   = module.restore_test_namespace.kubernetes_namespace_v1.this
}

# The restored data is real, so nothing can reach the pods that have it, and they can't reach anything
resource "kubernetes_network_policy_v1" "restored_volumes" {
  metadata {
    name      = "restored-volumes"
    namespace = module.restore_test_namespace.name
  }

  spec {
    pod_selector {
      # Set by the volume-restore-test module
      match_labels = { "app.kubernetes.io/name" = "volume-restore-check" }
    }
    policy_types = ["Ingress", "Egress"]
  }
}

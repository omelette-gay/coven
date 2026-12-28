# Where the tests that volumes' backups can be restored run. Each volume's comes from the volume-restore-test module: this
# is what they share.

resource "kubernetes_namespace_v1" "volume_restore_test" {
  metadata {
    # The volume-restore-test module refers to this by name
    name = "volume-restore-test"
    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
    }
  }
}

# The restored data is real, so nothing can reach the pods that have it, and they can't reach anything
resource "kubernetes_network_policy_v1" "restored_volumes" {
  metadata {
    name      = "restored-volumes"
    namespace = kubernetes_namespace_v1.volume_restore_test.metadata[0].name
  }

  spec {
    pod_selector {
      # Set by the volume-restore-test module's chart
      match_labels = { "app.kubernetes.io/name" = "volume-restore-check" }
    }
    policy_types = ["Ingress", "Egress"]
  }
}

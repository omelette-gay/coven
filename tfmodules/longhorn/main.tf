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

module "namespace" {
  source = "../namespace"

  name = var.namespace
  # Longhorn's manager, engine and CSI pods are privileged and mount host paths, to manage disks on the node
  pod_security         = "privileged"
  default_deny_ingress = false
}

moved {
  from = kubernetes_namespace_v1.longhorn
  to   = module.namespace.kubernetes_namespace_v1.this
}

# The host packages Longhorn needs (iSCSI) are installed by Ansible. The backup target's credentials and the recurring
# backup and trim jobs are made by platform, as the credentials come from Vault and the jobs are Longhorn custom
# resources.
resource "helm_release" "longhorn" {
  name        = "longhorn"
  namespace   = module.namespace.name
  repository  = "https://charts.longhorn.io"
  chart       = "longhorn"
  version     = "1.13.1"
  atomic      = true
  wait        = true
  timeout     = 900
  max_history = 10

  values = [yamlencode({
    defaultSettings = {
      concurrentAutomaticEngineUpgradePerNodeLimit = "3"
      storageOverProvisioningPercentage            = var.over_provisioning_percentage
      nodeDrainPolicy                              = "allow-if-replica-is-stopped"
      defaultDataLocality                          = "best-effort"
      # Give new volumes' PVs node affinity for their zone, for StorageClasses with volumeTopology (ADR 013). The CSI
      # plugin only reads it when it starts
      csiAllowedTopologyKeys = "topology.kubernetes.io/zone"
      # For volumes made through Longhorn's UI, e.g. restores; Kubernetes' come from the StorageClass
      defaultReplicaCount = { v1 = "1", v2 = "1" }
      # For the components Longhorn manages itself: the CSI driver, engine images and instance managers
      taintToleration = join(";", [for t in var.tolerations : "${t.key}${t.value == null ? "" : "=${t.value}"}:${t.effect}"])
    }
    # For the components the chart deploys: the managers, the UI and the driver deployer
    global = { tolerations = var.tolerations }
    # with no backup bucket (the testlab), volumes aren't backed up off-site
    defaultBackupStore = var.backup_bucket == null ? {} : {
      backupTarget                 = "s3://${var.backup_bucket}@europe-west2/"
      backupTargetCredentialSecret = var.backup_credentials_secret
      pollInterval                 = 180
    }
    persistence = {
      # The StorageClass is kubernetes_storage_class_v1.longhorn below
      createStorageClass = false
    }
    metrics = {
      serviceMonitor = { enabled = true }
    }
    # The only requests the chart sets: Longhorn creates the CSI, engine image and instance manager pods itself. The
    # instance managers' CPU request is the guaranteedInstanceManagerCPU setting, left at its default, and they have no
    # memory request
    longhornManager       = { resources = { requests = { cpu = "50m", memory = "512Mi" } } }
    longhornGlobalManager = { resources = { requests = { cpu = "10m", memory = "80Mi" } } }
    networkPolicies = {
      metricsScrapeSources = [{
        namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = var.monitoring_namespace } }
        podSelector       = { matchLabels = { prometheus = "kube-prometheus-kube-prome-prometheus" } }
      }]
    }
  })]
}

# Longhorn's UI has no login, and the chart only makes a policy for it when it has an Ingress. We only use it through
# `kubectl port-forward`, which a policy doesn't affect, so refuse everything else
resource "kubernetes_network_policy_v1" "longhorn_ui" {
  metadata {
    name      = "longhorn-ui"
    namespace = module.namespace.name
  }

  spec {
    pod_selector {
      match_labels = { app = "longhorn-ui" }
    }
    policy_types = ["Ingress"]
  }
}

# The default StorageClass, which Terraform owns as the chart's can't set volumeTopology (ADR 013). One replica, in the
# zone of the node the volume's first pod is scheduled to, which is permanent: the PV gets node affinity for that zone.
# It depends on the chart, which must have stopped managing `longhorn` first, or Longhorn would recreate its own
resource "kubernetes_storage_class_v1" "longhorn" {
  metadata {
    name        = "longhorn"
    annotations = { "storageclass.kubernetes.io/is-default-class" = "true" }
  }

  storage_provisioner    = "driver.longhorn.io"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  parameters = {
    numberOfReplicas          = "1"
    volumeTopology            = "zonal"
    dataLocality              = "best-effort"
    staleReplicaTimeout       = "30"
    fsType                    = "ext4"
    disableRevisionCounter    = "true"
    dataEngine                = "v1"
    unmapMarkSnapChainRemoved = "ignored"
    backupTargetName          = "default"
  }

  depends_on = [helm_release.longhorn]
}

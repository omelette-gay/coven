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
  # The ACL user clients log in as, and the key of its password in the Secret
  username = "default"
}

module "password" {
  source = "../generated-secret"

  keys                     = { (local.username) = 32 }
  vault_secret_name        = "${var.namespace}/valkey-password"
  k8s_secret_name          = "valkey-password"
  k8s_namespace            = var.namespace
  k8s_service_account_name = "valkey-password"
  vault_role_name          = "${var.namespace}-valkey-password"
}

resource "helm_release" "valkey" {
  name        = "valkey"
  namespace   = var.namespace
  repository  = "https://valkey.io/valkey-helm/"
  chart       = "valkey"
  version     = "1.1.1"
  atomic      = true
  wait        = true
  max_history = 10

  # The pod label is only added when it's set, so other instances' values don't change
  values = concat([
    yamlencode({
      resources = {
        requests = { cpu = "10m", memory = "32Mi" }
      }

      # The NetworkPolicy is the main control. The password is the backstop if it ever stops applying, as whoever can
      # write to Valkey can usually act as any user of the app that uses it
      auth = {
        enabled             = true
        usersExistingSecret = module.password.k8s_secret_name
        aclUsers = {
          (local.username) = { permissions = "~* &* +@all" }
        }
      }

      # Only pods labelled as clients can connect, and Valkey can reach nothing but DNS. The chart selects its own pods,
      # so the policy keeps applying whatever the chart's labels become
      networkPolicy = {
        enabled             = true
        allowExternal       = false
        allowExternalEgress = false
      }

      # A conditional between two objects of different shapes would make `enabled` a string, which the chart rejects
      persistence = merge(
        { enabled = var.storage_size != null },
        var.storage_size == null ? {} : { size = var.storage_size, storageClass = "longhorn" }
      )

      extraConfig = var.storage_size == null ? "save \"\"\nappendonly no\n" : "save \"\"\nappendonly yes\n"

      metrics = {
        enabled  = true
        exporter = { resources = { requests = { cpu = "10m", memory = "32Mi" } } }
        serviceMonitor = {
          enabled = true
        }
      }
    })],
    var.part_of == null ? [] : [yamlencode({ podLabels = { "app.kubernetes.io/part-of" = var.part_of } })],
  )
}

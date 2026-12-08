terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1"
    }
  }
}

# k3s creates these namespaces, so Terraform can only add labels to them. Every other namespace sets its Pod Security
# labels where Terraform creates it.
locals {
  k3s_namespaces = {
    # k3s's ServiceLB runs a pod per LoadBalancer service here, with hostPorts, NET_ADMIN and sysctls
    "kube-system"     = "privileged"
    "default"         = "baseline"
    "kube-public"     = "baseline"
    "kube-node-lease" = "baseline"
  }
}

resource "kubernetes_labels" "k3s_namespace" {
  for_each = local.k3s_namespaces

  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = each.key
  }
  labels = {
    "pod-security.kubernetes.io/enforce" = each.value
  }
}

# Pod Security Admission can't allow host networking without allowing everything, so namespaces that need it are
# `privileged` and this policy enforces the rest of `baseline` in its place: every check in
# https://kubernetes.io/docs/concepts/security/pod-security-standards/#baseline except host networking and host ports.
# Keep it in step with that page.
resource "kubernetes_manifest" "host_network_policy" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata = {
      name = var.host_network_policy_name
    }
    spec = {
      failurePolicy = "Fail"
      matchConstraints = {
        resourceRules = [{
          apiGroups   = [""]
          apiVersions = ["v1"]
          operations  = ["CREATE", "UPDATE"]
          resources   = ["pods", "pods/ephemeralcontainers"]
        }]
      }
      variables = [
        {
          name       = "containers"
          expression = "object.spec.containers + object.spec.?initContainers.orValue([]) + object.spec.?ephemeralContainers.orValue([])"
        },
        {
          # The pod's security context and each container's, for the checks that apply to both
          name       = "securityContexts"
          expression = "[object.spec.?securityContext.orValue({})] + variables.containers.map(c, c.?securityContext.orValue({}))"
        },
      ]
      validations = [
        {
          expression = "!object.spec.?hostPID.orValue(false) && !object.spec.?hostIPC.orValue(false)"
          message    = "Host PID and IPC namespaces are not allowed. Only host networking is."
        },
        {
          expression = "variables.securityContexts.all(s, !s.?windowsOptions.?hostProcess.orValue(false))"
          message    = "Windows HostProcess containers are not allowed."
        },
        {
          expression = "variables.containers.all(c, !c.?securityContext.?privileged.orValue(false))"
          message    = "Privileged containers are not allowed."
        },
        {
          expression = <<-EOT
            variables.containers.all(c, c.?securityContext.?capabilities.?add.orValue([]).all(cap, cap in [
              'AUDIT_WRITE', 'CHOWN', 'DAC_OVERRIDE', 'FOWNER', 'FSETID', 'KILL', 'MKNOD', 'NET_BIND_SERVICE',
              'SETFCAP', 'SETGID', 'SETPCAP', 'SETUID', 'SYS_CHROOT'
            ]))
          EOT
          message    = "Only the capabilities Pod Security's baseline level allows can be added."
        },
        {
          expression = "object.spec.?volumes.orValue([]).all(v, !has(v.hostPath))"
          message    = "hostPath volumes are not allowed."
        },
        {
          expression = <<-EOT
            variables.containers.all(c, [
              c.?livenessProbe.?httpGet.?host, c.?livenessProbe.?tcpSocket.?host,
              c.?readinessProbe.?httpGet.?host, c.?readinessProbe.?tcpSocket.?host,
              c.?startupProbe.?httpGet.?host, c.?startupProbe.?tcpSocket.?host,
              c.?lifecycle.?postStart.?httpGet.?host, c.?lifecycle.?postStart.?tcpSocket.?host,
              c.?lifecycle.?preStop.?httpGet.?host, c.?lifecycle.?preStop.?tcpSocket.?host
            ].all(h, h.orValue('') == ''))
          EOT
          message    = "Probes and lifecycle hooks can't set host."
        },
        {
          expression = <<-EOT
            variables.securityContexts.all(s, s.?appArmorProfile.?type.orValue('RuntimeDefault') != 'Unconfined') &&
            object.metadata.?annotations.orValue({}).all(k,
              !k.startsWith('container.apparmor.security.beta.kubernetes.io/') ||
              object.metadata.annotations[k] == 'runtime/default' ||
              object.metadata.annotations[k].startsWith('localhost/'))
          EOT
          message    = "AppArmor can't be set to Unconfined."
        },
        {
          expression = <<-EOT
            variables.securityContexts.all(s,
              s.?seLinuxOptions.?type.orValue('') in ['', 'container_t', 'container_init_t', 'container_kvm_t', 'container_engine_t'] &&
              s.?seLinuxOptions.?user.orValue('') == '' &&
              s.?seLinuxOptions.?role.orValue('') == '')
          EOT
          message    = "Only the SELinux types Pod Security's baseline level allows can be set, and user and role can't be."
        },
        {
          expression = "variables.containers.all(c, c.?securityContext.?procMount.orValue('Default') == 'Default')"
          message    = "procMount must be Default."
        },
        {
          expression = "variables.securityContexts.all(s, s.?seccompProfile.?type.orValue('RuntimeDefault') != 'Unconfined')"
          message    = "Seccomp can't be set to Unconfined."
        },
        {
          expression = <<-EOT
            object.spec.?securityContext.?sysctls.orValue([]).all(s, s.name in [
              'kernel.shm_rmid_forced', 'net.ipv4.ip_local_port_range', 'net.ipv4.ip_unprivileged_port_start',
              'net.ipv4.tcp_syncookies', 'net.ipv4.ping_group_range', 'net.ipv4.ip_local_reserved_ports',
              'net.ipv4.tcp_keepalive_time', 'net.ipv4.tcp_fin_timeout', 'net.ipv4.tcp_keepalive_intvl',
              'net.ipv4.tcp_keepalive_probes', 'net.ipv4.tcp_rmem', 'net.ipv4.tcp_wmem'
            ])
          EOT
          message    = "Only the sysctls Pod Security's baseline level allows can be set."
        },
      ]
    }
  }
}

resource "kubernetes_manifest" "host_network_policy_binding" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata = {
      name = var.host_network_policy_name
    }
    spec = {
      policyName        = kubernetes_manifest.host_network_policy.manifest.metadata.name
      validationActions = ["Deny"]
      matchResources = {
        namespaceSelector = {
          matchLabels = {
            (var.exception_label) = "host-network"
          }
        }
      }
    }
  }
}

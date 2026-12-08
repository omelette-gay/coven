variable "host_network_policy_name" {
  description = "Name of the ValidatingAdmissionPolicy (and its binding) that enforces Pod Security's baseline level, apart from host networking and host ports"
  type        = string
  default     = "pod-security-host-network"
}

variable "exception_label" {
  description = "Namespace label that binds the policy. Set it to `host-network` on a `privileged` namespace whose pods need host networking. tfmodules/app-namespace sets it, so keep the two in step"
  type        = string
  default     = "omelette.gay/pod-security-exception"
}

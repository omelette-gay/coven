variable "tolerations" {
  description = "Tolerations for the scan jobs and node collector, so they can run on tainted nodes (see ADR 013). The operator and the Trivy server stay where they are: the chart's top-level tolerations would apply to the server, which has a volume. Empty for none"
  type = list(object({
    key      = string
    operator = optional(string, "Equal")
    value    = optional(string)
    effect   = string
  }))
  default = []
}

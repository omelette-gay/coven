variable "claim_namespace" {
  description = "Namespace of the claim whose volume is backed up"
  type        = string
}

variable "claim_name" {
  description = "Name of the claim whose volume is backed up. The test is named after it, so it has to be unique among the tests"
  type        = string
  validation {
    condition     = length(var.claim_name) <= 52
    error_message = "claim_name must be at most 52 characters, the limit for a CronJob's name."
  }
}

variable "may_be_empty" {
  description = "Let the test pass if there are no files on the volume"
  type        = bool
  default     = false
}

variable "schedule" {
  description = "When to run the test, as a five-field cron expression in UTC. Make it monthly, on a different night from the other volumes'"
  type        = string
}

variable "zone" {
  description = "Zone (topology.kubernetes.io/zone) to run the test in, or null for any untainted node"
  type        = string
  default     = null
}

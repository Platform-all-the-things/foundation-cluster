variable "project_id" {
  description = "Invented placeholder project identifier (no live cloud apply in capability testing)."
  type        = string
  default     = "example-platform-staging-0000"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,29}$", var.project_id))
    error_message = "project_id must be lowercase alphanumeric and hyphens."
  }
}

variable "region" {
  description = "Cloud region for managed data resources."
  type        = string
  default     = "asia-southeast1"
}

variable "environment" {
  description = "Target tier (staging or production)."
  type        = string
  default     = "staging"
}

variable "org_profile" {
  description = "Platform organisation profile."
  type        = string
  default     = "foundation"
}

variable "org_owner" {
  description = "Owning team."
  type        = string
  default     = "platform-foundation"
}

variable "private_network_self_link" {
  description = "VPC network self-link for private database access."
  type        = string
  default     = "projects/example-platform-staging-0000/global/networks/platform-vpc"
}

variable "postgres_instance_name" {
  description = "Managed PostgreSQL instance name."
  type        = string
  default     = "platform-staging-pg"
}

variable "postgres_version" {
  description = "Managed PostgreSQL engine version."
  type        = string
  default     = "POSTGRES_18"
}

variable "postgres_ssl_mode" {
  description = "TLS enforcement mode for managed PostgreSQL."
  type        = string
  default     = "ENCRYPTED_ONLY"
}

variable "postgres_public_ipv4_enabled" {
  description = "Whether public IPv4 is enabled on managed PostgreSQL (must remain false)."
  type        = bool
  default     = false
}

variable "postgres_deletion_protection" {
  description = "Deletion protection toggle (mandatory in production)."
  type        = bool
  default     = true
}

variable "postgres_databases" {
  description = "Databases provisioned in the managed PostgreSQL instance."
  type        = list(string)
  default     = ["kagent", "agentregistry", "hold_desk"]
}

variable "storage_bucket_name" {
  description = "Object storage bucket name (invented placeholder)."
  type        = string
  default     = "example-platform-staging-artifacts-0000"
}

variable "storage_public_access_prevention" {
  description = "Bucket public access prevention mode (must remain enforced)."
  type        = string
  default     = "enforced"
}

variable "storage_uniform_bucket_level_access" {
  description = "Require IAM-only uniform bucket-level access."
  type        = bool
  default     = true
}

variable "storage_retention_days" {
  description = "Object retention period in days."
  type        = number
  default     = 90
}

variable "storage_force_destroy" {
  description = "Allow destroying non-empty buckets (must remain false)."
  type        = bool
  default     = false
}

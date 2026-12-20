variable "environment" {
  description = "Target deployment tier (staging or production)."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be staging or production."
  }
}

variable "org_profile" {
  description = "Platform organisation profile label."
  type        = string
  default     = "foundation"

  validation {
    condition     = contains(["release", "foundation", "tooling", "governance"], var.org_profile)
    error_message = "org_profile must be a non-sandbox profile."
  }
}

variable "org_owner" {
  description = "Owning team label in kebab-case."
  type        = string
  default     = "platform-foundation"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]*(-[a-z0-9]+)*$", var.org_owner))
    error_message = "org_owner must be lowercase kebab-case."
  }
}

variable "org_repo" {
  description = "Source repository label."
  type        = string
  default     = "foundation-cluster"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]*(-[a-z0-9]+)*$", var.org_repo))
    error_message = "org_repo must be lowercase kebab-case."
  }
}

variable "bucket_name" {
  description = "Globally unique object storage bucket name (invented placeholder in plan-only configs)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name must be lowercase alphanumeric and hyphens, 4 to 63 characters."
  }
}

variable "location" {
  description = "Cloud storage bucket region or multi-region."
  type        = string

  validation {
    condition     = length(trimspace(var.location)) > 0
    error_message = "location must be non-empty."
  }
}

variable "public_access_prevention" {
  description = "Public access prevention policy. Must remain enforced."
  type        = string
  default     = "enforced"

  validation {
    condition     = var.public_access_prevention == "enforced"
    error_message = "public_access_prevention must be enforced; public buckets are forbidden."
  }
}

variable "uniform_bucket_level_access" {
  description = "Enforces IAM-only bucket access without legacy per-object ACLs."
  type        = bool
  default     = true

  validation {
    condition     = var.uniform_bucket_level_access == true
    error_message = "uniform_bucket_level_access must be true."
  }
}

variable "versioning_enabled" {
  description = "Enables object versioning for auditability and recovery."
  type        = bool
  default     = true

  validation {
    condition     = var.versioning_enabled == true
    error_message = "versioning_enabled must be true."
  }
}

variable "retention_days" {
  description = "Minimum object retention period in days."
  type        = number
  default     = 90

  validation {
    condition     = var.retention_days >= 30 && floor(var.retention_days) == var.retention_days
    error_message = "retention_days must be a whole number >= 30."
  }
}

variable "force_destroy" {
  description = "Allow destroying non-empty buckets. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.force_destroy == false
    error_message = "force_destroy must be false to prevent accidental data loss."
  }
}

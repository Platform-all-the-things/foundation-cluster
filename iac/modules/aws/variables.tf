variable "environment" {
  description = "Target deployment tier (staging or production)."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be staging or production (local uses in-cluster shared-postgres)."
  }
}

variable "org_profile" {
  description = "Platform organisation profile label."
  type        = string
  default     = "foundation"

  validation {
    condition     = contains(["release", "foundation", "tooling", "governance"], var.org_profile)
    error_message = "org_profile must be a non-sandbox profile (release, foundation, tooling, or governance)."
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

variable "region" {
  description = "AWS region for all provisioned data and network resources."
  type        = string

  validation {
    condition     = length(trimspace(var.region)) > 0
    error_message = "region must be non-empty."
  }
}

# --- Private networking skeleton ---

variable "vpc_cidr" {
  description = "CIDR block for the private platform VPC."
  type        = string
  default     = "10.50.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid CIDR block."
  }
}

variable "private_subnet_cidrs" {
  description = "At least two private subnet CIDRs across distinct AZs for multi-AZ RDS."
  type        = list(string)
  default     = ["10.50.1.0/24", "10.50.2.0/24"]

  validation {
    condition     = length(var.private_subnet_cidrs) >= 2 && alltrue([for c in var.private_subnet_cidrs : can(cidrhost(c, 0))])
    error_message = "private_subnet_cidrs must contain at least 2 valid CIDR blocks."
  }
}

variable "availability_zones" {
  description = "Availability zones paired with private_subnet_cidrs."
  type        = list(string)
  default     = ["ap-southeast-1a", "ap-southeast-1b"]

  validation {
    condition     = length(var.availability_zones) >= 2
    error_message = "availability_zones must contain at least 2 availability zones."
  }
}

# --- KMS key with rotation ---

variable "kms_key_alias" {
  description = "KMS key alias for customer-managed encryption of RDS and S3."
  type        = string

  validation {
    condition     = length(trimspace(var.kms_key_alias)) > 0 && can(regex("^alias/[a-zA-Z0-9/_-]{3,64}$", var.kms_key_alias))
    error_message = "kms_key_alias must be provided in alias/<name> format; customer-managed encryption key is required."
  }
}

variable "kms_enable_key_rotation" {
  description = "Enables automatic annual KMS key rotation. Must remain true."
  type        = bool
  default     = true

  validation {
    condition     = var.kms_enable_key_rotation == true
    error_message = "kms_enable_key_rotation must be true."
  }
}

variable "kms_deletion_window_in_days" {
  description = "Waiting period in days before KMS key deletion."
  type        = number
  default     = 30

  validation {
    condition     = var.kms_deletion_window_in_days >= 14 && var.kms_deletion_window_in_days <= 30 && floor(var.kms_deletion_window_in_days) == var.kms_deletion_window_in_days
    error_message = "kms_deletion_window_in_days must be a whole number between 14 and 30."
  }
}

# --- Managed PostgreSQL (RDS Multi-AZ) ---

variable "instance_name" {
  description = "Managed RDS PostgreSQL instance identifier."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,40}$", var.instance_name))
    error_message = "instance_name must be lowercase kebab-case between 3 and 41 characters."
  }
}

variable "postgres_version" {
  description = "RDS PostgreSQL engine version."
  type        = string
  default     = "16.4"

  validation {
    condition     = can(regex("^1[67](\\.[0-9]+)?$", var.postgres_version))
    error_message = "postgres_version must be PostgreSQL 16.x or 17.x."
  }
}

variable "instance_class" {
  description = "RDS PostgreSQL instance class."
  type        = string
  default     = "db.m6i.large"
}

variable "allocated_storage_gb" {
  description = "Allocated storage in GiB for RDS PostgreSQL."
  type        = number
  default     = 50

  validation {
    condition     = var.allocated_storage_gb >= 20
    error_message = "allocated_storage_gb must be at least 20."
  }
}

variable "publicly_accessible" {
  description = "Whether RDS has a public IP address. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.publicly_accessible == false
    error_message = "publicly_accessible must be false; managed Postgres must stay private."
  }
}

variable "multi_az" {
  description = "Enables Multi-AZ deployment for RDS (global.cloud.database.multiZone). Mandatory in production."
  type        = bool
  default     = true
}

variable "database_rpo_minutes" {
  description = "Configured Recovery Point Objective in minutes (global.cloud.database.rpoMinutes)."
  type        = number
  default     = 5

  validation {
    condition     = var.database_rpo_minutes >= 1 && floor(var.database_rpo_minutes) == var.database_rpo_minutes
    error_message = "database_rpo_minutes must be a positive whole number."
  }
}

variable "database_rto_minutes" {
  description = "Configured Recovery Time Objective in minutes (global.cloud.database.rtoMinutes)."
  type        = number
  default     = 30

  validation {
    condition     = var.database_rto_minutes >= 1 && floor(var.database_rto_minutes) == var.database_rto_minutes
    error_message = "database_rto_minutes must be a positive whole number."
  }
}

variable "tier_rpo_targets_minutes" {
  description = "Maximum allowed RPO in minutes per deployment tier (aligned with compliance-profile.yaml availability.rpo_minutes)."
  type        = map(number)
  default = {
    staging    = 60
    production = 5
  }

  validation {
    condition = (
      contains(keys(var.tier_rpo_targets_minutes), "staging") &&
      contains(keys(var.tier_rpo_targets_minutes), "production") &&
      alltrue([for _, v in var.tier_rpo_targets_minutes : v >= 1 && floor(v) == v])
    )
    error_message = "tier_rpo_targets_minutes must define positive whole-number targets for staging and production."
  }
}

variable "tier_rto_targets_minutes" {
  description = "Maximum allowed RTO in minutes per deployment tier (aligned with compliance-profile.yaml availability.rto_minutes)."
  type        = map(number)
  default = {
    staging    = 240
    production = 60
  }

  validation {
    condition = (
      contains(keys(var.tier_rto_targets_minutes), "staging") &&
      contains(keys(var.tier_rto_targets_minutes), "production") &&
      alltrue([for _, v in var.tier_rto_targets_minutes : v >= 1 && floor(v) == v])
    )
    error_message = "tier_rto_targets_minutes must define positive whole-number targets for staging and production."
  }
}

variable "storage_encrypted" {
  description = "Enables KMS encryption at rest for RDS storage. Must remain true."
  type        = bool
  default     = true

  validation {
    condition     = var.storage_encrypted == true
    error_message = "storage_encrypted must be true."
  }
}

variable "deletion_protection" {
  description = "Prevents accidental deletion of the RDS instance. Mandatory in production."
  type        = bool
  default     = true
}

variable "backup_retention_period" {
  description = "Automated backup retention period in days for RDS."
  type        = number
  default     = 35

  validation {
    condition     = var.backup_retention_period >= 7 && var.backup_retention_period <= 35 && floor(var.backup_retention_period) == var.backup_retention_period
    error_message = "backup_retention_period must be a whole number between 7 and 35."
  }
}

variable "initial_database_name" {
  description = "Initial logical database name created on the RDS instance."
  type        = string
  default     = "hold_desk"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{1,40}$", var.initial_database_name))
    error_message = "initial_database_name must be lowercase snake_case."
  }
}

# --- S3 with Object Lock ---

variable "bucket_name" {
  description = "Globally unique S3 bucket name (invented placeholder in plan-only configs)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name must be lowercase alphanumeric and hyphens, 4 to 63 characters."
  }
}

variable "block_public_access" {
  description = "Blocks all public ACLs and bucket policies on S3. Must remain true."
  type        = bool
  default     = true

  validation {
    condition     = var.block_public_access == true
    error_message = "block_public_access must be true; public buckets are forbidden."
  }
}

variable "object_lock_mode" {
  description = "S3 Object Lock default retention mode (COMPLIANCE or GOVERNANCE). Production requires COMPLIANCE."
  type        = string
  default     = "COMPLIANCE"

  validation {
    condition     = contains(["COMPLIANCE", "GOVERNANCE"], var.object_lock_mode)
    error_message = "object_lock_mode must be COMPLIANCE or GOVERNANCE."
  }
}

variable "retention_days" {
  description = "Minimum S3 Object Lock retention period in days."
  type        = number
  default     = 90

  validation {
    condition     = var.retention_days >= 30 && floor(var.retention_days) == var.retention_days
    error_message = "retention_days must be a whole number >= 30."
  }
}

variable "force_destroy" {
  description = "Allow destroying non-empty S3 buckets. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.force_destroy == false
    error_message = "force_destroy must be false to prevent accidental data loss."
  }
}

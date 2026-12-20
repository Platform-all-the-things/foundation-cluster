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

variable "instance_name" {
  description = "Managed PostgreSQL instance identifier."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,40}$", var.instance_name))
    error_message = "instance_name must be lowercase kebab-case between 3 and 41 characters."
  }
}

variable "region" {
  description = "Cloud region for the managed PostgreSQL instance."
  type        = string

  validation {
    condition     = length(trimspace(var.region)) > 0
    error_message = "region must be non-empty."
  }
}

variable "postgres_version" {
  description = "Managed PostgreSQL major engine version."
  type        = string
  default     = "POSTGRES_18"

  validation {
    condition     = contains(["POSTGRES_17", "POSTGRES_18"], var.postgres_version)
    error_message = "postgres_version must be POSTGRES_17 or POSTGRES_18."
  }
}

variable "tier" {
  description = "Database machine tier."
  type        = string
  default     = "db-custom-2-7680"
}

variable "private_network_self_link" {
  description = "VPC network self-link used for private service access."
  type        = string

  validation {
    condition     = can(regex("^projects/[a-z][a-z0-9-]{4,30}/global/networks/[a-z][a-z0-9-]{1,62}$", var.private_network_self_link))
    error_message = "private_network_self_link must be a valid VPC network resource path."
  }
}

variable "ssl_mode" {
  description = "Transport encryption requirement for client connections."
  type        = string
  default     = "ENCRYPTED_ONLY"

  validation {
    condition     = contains(["ENCRYPTED_ONLY", "TRUSTED_CLIENT_CERTIFICATE_REQUIRED"], var.ssl_mode)
    error_message = "ssl_mode must enforce TLS (ENCRYPTED_ONLY or TRUSTED_CLIENT_CERTIFICATE_REQUIRED)."
  }
}

variable "public_ipv4_enabled" {
  description = "Whether a public IPv4 address is allocated. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.public_ipv4_enabled == false
    error_message = "public_ipv4_enabled must be false; managed Postgres must stay private."
  }
}

variable "backup_enabled" {
  description = "Whether automated daily backups and point-in-time recovery are enabled."
  type        = bool
  default     = true

  validation {
    condition     = var.backup_enabled == true
    error_message = "backup_enabled must be true for managed PostgreSQL."
  }
}

variable "deletion_protection" {
  description = "Protects the database instance from accidental deletion. Mandatory in production."
  type        = bool
  default     = true
}

variable "databases" {
  description = "Logical databases created inside the managed instance."
  type        = list(string)
  default     = ["kagent", "agentregistry", "hold_desk"]

  validation {
    condition     = length(var.databases) > 0 && alltrue([for d in var.databases : can(regex("^[a-z][a-z0-9_]{1,40}$", d))])
    error_message = "databases must be a non-empty list of lowercase snake_case identifiers."
  }
}

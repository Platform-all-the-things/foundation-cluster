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

variable "location" {
  description = "Azure region for all provisioned data and network resources."
  type        = string

  validation {
    condition     = length(trimspace(var.location)) > 0
    error_message = "location must be non-empty."
  }
}

variable "resource_group_name" {
  description = "Azure resource group name for the platform data plane."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,60}$", var.resource_group_name))
    error_message = "resource_group_name must be lowercase kebab-case between 3 and 61 characters."
  }
}

variable "tenant_id" {
  description = "Microsoft Entra tenant UUID (invented placeholder in plan-only configs)."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.tenant_id))
    error_message = "tenant_id must be a lowercase UUID."
  }
}

# --- Private network skeleton ---

variable "vnet_name" {
  description = "Virtual network name for private platform data services."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,60}$", var.vnet_name))
    error_message = "vnet_name must be lowercase kebab-case between 3 and 61 characters."
  }
}

variable "vnet_address_space" {
  description = "CIDR address space for the private virtual network."
  type        = list(string)
  default     = ["10.40.0.0/16"]

  validation {
    condition     = length(var.vnet_address_space) > 0 && alltrue([for c in var.vnet_address_space : can(cidrhost(c, 0))])
    error_message = "vnet_address_space must be a non-empty list of valid CIDR blocks."
  }
}

variable "postgres_subnet_prefix" {
  description = "Delegated subnet CIDR for Azure Database for PostgreSQL Flexible Server."
  type        = string
  default     = "10.40.1.0/24"

  validation {
    condition     = can(cidrhost(var.postgres_subnet_prefix, 0))
    error_message = "postgres_subnet_prefix must be a valid CIDR block."
  }
}

variable "private_endpoints_subnet_prefix" {
  description = "Subnet CIDR for private endpoints (Storage and Key Vault)."
  type        = string
  default     = "10.40.2.0/24"

  validation {
    condition     = can(cidrhost(var.private_endpoints_subnet_prefix, 0))
    error_message = "private_endpoints_subnet_prefix must be a valid CIDR block."
  }
}

# --- Key Vault and customer-managed encryption key ---

variable "key_vault_name" {
  description = "Globally unique Azure Key Vault name (3 to 24 lowercase alphanumeric and hyphens)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,22}[a-z0-9]$", var.key_vault_name))
    error_message = "key_vault_name must be 3 to 24 lowercase alphanumeric characters and hyphens."
  }
}

variable "key_vault_purge_protection_enabled" {
  description = "Prevents permanent purging of soft-deleted vaults and keys. Must remain true."
  type        = bool
  default     = true

  validation {
    condition     = var.key_vault_purge_protection_enabled == true
    error_message = "key_vault_purge_protection_enabled must be true."
  }
}

variable "key_vault_soft_delete_retention_days" {
  description = "Soft-delete retention window for Key Vault in days."
  type        = number
  default     = 90

  validation {
    condition     = var.key_vault_soft_delete_retention_days >= 30 && var.key_vault_soft_delete_retention_days <= 90 && floor(var.key_vault_soft_delete_retention_days) == var.key_vault_soft_delete_retention_days
    error_message = "key_vault_soft_delete_retention_days must be a whole number between 30 and 90."
  }
}

variable "key_vault_public_network_access_enabled" {
  description = "Whether public network access is allowed on Key Vault. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.key_vault_public_network_access_enabled == false
    error_message = "key_vault_public_network_access_enabled must be false; Key Vault must stay private."
  }
}

variable "encryption_key_name" {
  description = "Name of the customer-managed encryption key in Key Vault used for Postgres and object storage."
  type        = string

  validation {
    condition     = length(trimspace(var.encryption_key_name)) > 0 && can(regex("^[a-zA-Z][a-zA-Z0-9-]{2,62}$", var.encryption_key_name))
    error_message = "encryption_key_name must be provided (3 to 63 alphanumeric/hyphen characters); customer-managed encryption key is required."
  }
}

# --- Managed PostgreSQL Flexible Server ---

variable "instance_name" {
  description = "Managed PostgreSQL Flexible Server identifier."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,40}$", var.instance_name))
    error_message = "instance_name must be lowercase kebab-case between 3 and 41 characters."
  }
}

variable "postgres_version" {
  description = "Managed PostgreSQL major engine version."
  type        = string
  default     = "16"

  validation {
    condition     = contains(["16", "17"], var.postgres_version)
    error_message = "postgres_version must be 16 or 17."
  }
}

variable "postgres_sku_name" {
  description = "Azure PostgreSQL Flexible Server SKU."
  type        = string
  default     = "GP_Standard_D2s_v3"
}

variable "postgres_storage_mb" {
  description = "Allocated storage in MB for PostgreSQL Flexible Server."
  type        = number
  default     = 32768

  validation {
    condition     = var.postgres_storage_mb >= 32768
    error_message = "postgres_storage_mb must be at least 32768."
  }
}

variable "postgres_public_network_access_enabled" {
  description = "Whether public network access is enabled on PostgreSQL. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.postgres_public_network_access_enabled == false
    error_message = "postgres_public_network_access_enabled must be false; managed Postgres must stay private."
  }
}

variable "postgres_multi_zone" {
  description = "Whether managed PostgreSQL is deployed across multiple availability zones (global.cloud.database.multiZone). Production requires true."
  type        = bool
  default     = true
}

variable "postgres_high_availability_mode" {
  description = "Optional explicit high availability mode (ZoneRedundant or SameZone). Defaults to ZoneRedundant when postgres_multi_zone is true and SameZone when false. Production requires ZoneRedundant."
  type        = string
  default     = null

  validation {
    condition     = var.postgres_high_availability_mode == null ? true : contains(["ZoneRedundant", "SameZone"], var.postgres_high_availability_mode)
    error_message = "postgres_high_availability_mode must be null, ZoneRedundant, or SameZone."
  }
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

variable "postgres_backup_retention_days" {
  description = "Automated backup retention period in days for PostgreSQL Flexible Server."
  type        = number
  default     = 35

  validation {
    condition     = var.postgres_backup_retention_days >= 7 && var.postgres_backup_retention_days <= 35 && floor(var.postgres_backup_retention_days) == var.postgres_backup_retention_days
    error_message = "postgres_backup_retention_days must be a whole number between 7 and 35."
  }
}

variable "postgres_zone" {
  description = "Primary availability zone for PostgreSQL Flexible Server."
  type        = string
  default     = "1"

  validation {
    condition     = contains(["1", "2", "3"], var.postgres_zone)
    error_message = "postgres_zone must be 1, 2, or 3."
  }
}

variable "postgres_standby_zone" {
  description = "Standby availability zone when ZoneRedundant HA is enabled."
  type        = string
  default     = "2"

  validation {
    condition     = contains(["1", "2", "3"], var.postgres_standby_zone)
    error_message = "postgres_standby_zone must be 1, 2, or 3."
  }
}

variable "databases" {
  description = "Logical databases created inside the managed PostgreSQL Flexible Server."
  type        = list(string)
  default     = ["kagent", "agentregistry", "hold_desk"]

  validation {
    condition     = length(var.databases) > 0 && alltrue([for d in var.databases : can(regex("^[a-z][a-z0-9_]{1,40}$", d))])
    error_message = "databases must be a non-empty list of lowercase snake_case identifiers."
  }
}

# --- Object storage with immutability policy ---

variable "storage_account_name" {
  description = "Globally unique Azure Storage Account name (3 to 24 lowercase alphanumeric characters)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]{3,24}$", var.storage_account_name))
    error_message = "storage_account_name must be 3 to 24 lowercase alphanumeric characters."
  }
}

variable "storage_container_name" {
  description = "Blob container name for immutable audit and artifact storage."
  type        = string
  default     = "platform-audit"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,61}[a-z0-9]$", var.storage_container_name))
    error_message = "storage_container_name must be lowercase alphanumeric and hyphens, 4 to 63 characters."
  }
}

variable "storage_public_network_access_enabled" {
  description = "Whether public network access is enabled on the Storage Account. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.storage_public_network_access_enabled == false
    error_message = "storage_public_network_access_enabled must be false; public object storage is forbidden."
  }
}

variable "storage_allow_nested_items_to_be_public" {
  description = "Whether anonymous public blob access is permitted. Must remain false."
  type        = bool
  default     = false

  validation {
    condition     = var.storage_allow_nested_items_to_be_public == false
    error_message = "storage_allow_nested_items_to_be_public must be false."
  }
}

variable "storage_min_tls_version" {
  description = "Minimum TLS version for Storage Account requests."
  type        = string
  default     = "TLS1_2"

  validation {
    condition     = var.storage_min_tls_version == "TLS1_2"
    error_message = "storage_min_tls_version must be TLS1_2."
  }
}

variable "retention_days" {
  description = "Minimum immutability and soft-delete retention period in days for object storage."
  type        = number
  default     = 90

  validation {
    condition     = var.retention_days >= 30 && floor(var.retention_days) == var.retention_days
    error_message = "retention_days must be a whole number >= 30."
  }
}

variable "immutability_policy_state" {
  description = "Immutability policy state on the storage account (Locked or Unlocked). Production requires Locked."
  type        = string
  default     = "Locked"

  validation {
    condition     = contains(["Locked", "Unlocked"], var.immutability_policy_state)
    error_message = "immutability_policy_state must be Locked or Unlocked."
  }
}

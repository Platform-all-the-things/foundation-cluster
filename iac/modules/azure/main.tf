locals {
  tags = {
    org_profile = var.org_profile
    org_owner   = var.org_owner
    org_repo    = var.org_repo
    environment = var.environment
  }
  effective_ha_mode    = var.postgres_high_availability_mode != null ? var.postgres_high_availability_mode : (var.postgres_multi_zone ? "ZoneRedundant" : "SameZone")
  effective_multi_zone = var.postgres_multi_zone && local.effective_ha_mode == "ZoneRedundant"
}

# --- Resource Group & Private Network Skeleton ---

resource "azurerm_resource_group" "this" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

resource "azurerm_virtual_network" "this" {
  name                = var.vnet_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = var.vnet_address_space
  tags                = local.tags
}

resource "azurerm_subnet" "postgres" {
  name                 = "snet-postgres"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.postgres_subnet_prefix]

  delegation {
    name = "postgres-flexible-server"
    service_delegation {
      name = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = [
        "Microsoft.Network/virtualNetworks/subnets/join/action",
      ]
    }
  }
}

resource "azurerm_subnet" "private_endpoints" {
  name                              = "snet-private-endpoints"
  resource_group_name               = azurerm_resource_group.this.name
  virtual_network_name              = azurerm_virtual_network.this.name
  address_prefixes                  = [var.private_endpoints_subnet_prefix]
  private_endpoint_network_policies = "Enabled"
}

resource "azurerm_private_dns_zone" "postgres" {
  name                = "privatelink.postgres.database.azure.com"
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  name                  = "${var.vnet_name}-postgres-dns-link"
  resource_group_name   = azurerm_resource_group.this.name
  private_dns_zone_name = azurerm_private_dns_zone.postgres.name
  virtual_network_id    = azurerm_virtual_network.this.id
  tags                  = local.tags
}

# --- User-Assigned Managed Identity for CMK Access ---

resource "azurerm_user_assigned_identity" "cmk" {
  name                = "${var.instance_name}-cmk-id"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

# --- Key Vault with Purge Protection & CMK ---

# nosemgrep: terraform.azure.security.keyvault.keyvault-purge-enabled.keyvault-purge-enabled -- purge protection comes from var.key_vault_purge_protection_enabled, whose validation only accepts true
resource "azurerm_key_vault" "this" {
  name                          = var.key_vault_name
  location                      = azurerm_resource_group.this.location
  resource_group_name           = azurerm_resource_group.this.name
  tenant_id                     = var.tenant_id
  sku_name                      = "standard"
  purge_protection_enabled      = var.key_vault_purge_protection_enabled
  soft_delete_retention_days    = var.key_vault_soft_delete_retention_days
  public_network_access_enabled = var.key_vault_public_network_access_enabled
  rbac_authorization_enabled    = true
  tags                          = local.tags

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
  }
}

# nosemgrep: terraform.azure.security.keyvault.keyvault-ensure-key-expires.keyvault-ensure-key-expires -- expiry is set by rotation_policy.expire_after (P365D) on every key version; a fixed expiration_date would lapse the key
resource "azurerm_key_vault_key" "platform" {
  name         = var.encryption_key_name
  key_vault_id = azurerm_key_vault.this.id
  key_type     = "RSA"
  key_size     = 3072
  key_opts     = ["decrypt", "encrypt", "sign", "unwrapKey", "verify", "wrapKey"]

  rotation_policy {
    automatic {
      time_before_expiry = "P30D"
    }
    expire_after         = "P365D"
    notify_before_expiry = "P60D"
  }
}

resource "azurerm_private_endpoint" "key_vault" {
  name                = "pe-${var.key_vault_name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.private_endpoints.id
  tags                = local.tags

  private_service_connection {
    name                           = "psc-${var.key_vault_name}"
    private_connection_resource_id = azurerm_key_vault.this.id
    is_manual_connection           = false
    subresource_names              = ["vault"]
  }
}

# --- Managed PostgreSQL Flexible Server ---

resource "azurerm_postgresql_flexible_server" "this" {
  name                          = var.instance_name
  resource_group_name           = azurerm_resource_group.this.name
  location                      = azurerm_resource_group.this.location
  version                       = var.postgres_version
  sku_name                      = var.postgres_sku_name
  storage_mb                    = var.postgres_storage_mb
  zone                          = var.postgres_zone
  delegated_subnet_id           = azurerm_subnet.postgres.id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = var.postgres_public_network_access_enabled
  backup_retention_days         = var.postgres_backup_retention_days
  geo_redundant_backup_enabled  = false
  tags                          = local.tags

  authentication {
    active_directory_auth_enabled = true
    password_auth_enabled         = false
    tenant_id                     = var.tenant_id
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.cmk.id]
  }

  customer_managed_key {
    key_vault_key_id                  = azurerm_key_vault_key.platform.id
    primary_user_assigned_identity_id = azurerm_user_assigned_identity.cmk.id
  }

  high_availability {
    mode                      = local.effective_ha_mode
    standby_availability_zone = local.effective_ha_mode == "ZoneRedundant" ? var.postgres_standby_zone : null
  }

  lifecycle {
    precondition {
      condition     = var.environment != "production" || var.postgres_multi_zone == true
      error_message = "production managed PostgreSQL requires postgres_multi_zone = true (multiZone must not be false)."
    }
    precondition {
      condition     = var.environment != "production" || local.effective_ha_mode == "ZoneRedundant"
      error_message = "production managed PostgreSQL requires ZoneRedundant high availability."
    }
    precondition {
      condition     = local.effective_ha_mode != "ZoneRedundant" || var.postgres_zone != var.postgres_standby_zone
      error_message = "ZoneRedundant high availability requires standby_availability_zone to differ from primary zone."
    }
    precondition {
      condition     = var.database_rpo_minutes <= var.tier_rpo_targets_minutes[var.environment]
      error_message = "database_rpo_minutes (${var.database_rpo_minutes}) exceeds the ${var.environment} tier target (${var.tier_rpo_targets_minutes[var.environment]} minutes)."
    }
    precondition {
      condition     = var.database_rto_minutes <= var.tier_rto_targets_minutes[var.environment]
      error_message = "database_rto_minutes (${var.database_rto_minutes}) exceeds the ${var.environment} tier target (${var.tier_rto_targets_minutes[var.environment]} minutes)."
    }
  }

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres]
}

resource "azurerm_postgresql_flexible_server_configuration" "require_secure_transport" {
  name      = "require_secure_transport"
  server_id = azurerm_postgresql_flexible_server.this.id
  value     = "on"
}

resource "azurerm_postgresql_flexible_server_database" "db" {
  for_each = toset(var.databases)

  name      = each.value
  server_id = azurerm_postgresql_flexible_server.this.id
  collation = "en_US.utf8"
  charset   = "UTF8"
}

# --- Object Storage with Immutability Policy & CMK ---

# Accepted: the bypass is limited to trusted Azure services behind default_action Deny with shared keys off; no queue service is used; TLS 1.2 comes from var.storage_min_tls_version, whose validation only accepts TLS1_2.
# nosemgrep: terraform.azure.security.storage.storage-allow-microsoft-service-bypass.storage-allow-microsoft-service-bypass, terraform.azure.security.storage.storage-queue-services-logging.storage-queue-services-logging, terraform.azure.security.storage.storage-use-secure-tls-policy.storage-use-secure-tls-policy
resource "azurerm_storage_account" "this" {
  name                             = var.storage_account_name
  resource_group_name              = azurerm_resource_group.this.name
  location                         = azurerm_resource_group.this.location
  account_tier                     = "Standard"
  account_replication_type         = var.environment == "production" ? "ZRS" : "LRS"
  min_tls_version                  = var.storage_min_tls_version
  https_traffic_only_enabled       = true
  public_network_access_enabled    = var.storage_public_network_access_enabled
  allow_nested_items_to_be_public  = var.storage_allow_nested_items_to_be_public
  shared_access_key_enabled        = false
  default_to_oauth_authentication  = true
  cross_tenant_replication_enabled = false
  tags                             = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.cmk.id]
  }

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = var.retention_days
    }

    container_delete_retention_policy {
      days = var.retention_days
    }
  }

  immutability_policy {
    allow_protected_append_writes = true
    state                         = var.immutability_policy_state
    period_since_creation_in_days = var.retention_days
  }

  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
  }

  lifecycle {
    precondition {
      condition     = var.environment != "production" || var.immutability_policy_state == "Locked"
      error_message = "production object storage requires a Locked immutability policy."
    }
  }
}

resource "azurerm_storage_account_customer_managed_key" "this" {
  storage_account_id        = azurerm_storage_account.this.id
  key_vault_key_id          = azurerm_key_vault_key.platform.id
  user_assigned_identity_id = azurerm_user_assigned_identity.cmk.id
}

resource "azurerm_storage_container" "audit" {
  name                  = var.storage_container_name
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

resource "azurerm_private_endpoint" "storage" {
  name                = "pe-${var.storage_account_name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.private_endpoints.id
  tags                = local.tags

  private_service_connection {
    name                           = "psc-${var.storage_account_name}"
    private_connection_resource_id = azurerm_storage_account.this.id
    is_manual_connection           = false
    subresource_names              = ["blob"]
  }
}

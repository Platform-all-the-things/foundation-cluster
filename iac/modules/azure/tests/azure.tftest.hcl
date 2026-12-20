mock_provider "azurerm" {
  mock_resource "azurerm_virtual_network" {
    defaults = {
      id = "/subscriptions/00000000-0000-4000-8000-000000000000/resourceGroups/rg-example-platform-staging/providers/Microsoft.Network/virtualNetworks/vnet-example-staging"
    }
  }

  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-4000-8000-000000000000/resourceGroups/rg-example-platform-staging/providers/Microsoft.Network/virtualNetworks/vnet-example-staging/subnets/snet-example"
    }
  }

  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-4000-8000-000000000000/resourceGroups/rg-example-platform-staging/providers/Microsoft.Network/privateDnsZones/privatelink.postgres.database.azure.com"
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id = "/subscriptions/00000000-0000-4000-8000-000000000000/resourceGroups/rg-example-platform-staging/providers/Microsoft.ManagedIdentity/userAssignedIdentities/pg-example-staging-0001-cmk-id"
    }
  }

  mock_resource "azurerm_key_vault" {
    defaults = {
      id        = "/subscriptions/00000000-0000-4000-8000-000000000000/resourceGroups/rg-example-platform-staging/providers/Microsoft.KeyVault/vaults/kv-example-stg-0001"
      vault_uri = "https://kv-example-stg-0001.vault.azure.net/"
    }
  }

  mock_resource "azurerm_key_vault_key" {
    defaults = {
      id             = "https://kv-example-stg-0001.vault.azure.net/keys/platform-data-cmk/00000000000000000000000000000001"
      versionless_id = "https://kv-example-stg-0001.vault.azure.net/keys/platform-data-cmk"
    }
  }

  mock_resource "azurerm_postgresql_flexible_server" {
    defaults = {
      id   = "/subscriptions/00000000-0000-4000-8000-000000000000/resourceGroups/rg-example-platform-staging/providers/Microsoft.DBforPostgreSQL/flexibleServers/pg-example-staging-0001"
      fqdn = "pg-example-staging-0001.postgres.database.azure.com"
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id = "/subscriptions/00000000-0000-4000-8000-000000000000/resourceGroups/rg-example-platform-staging/providers/Microsoft.Storage/storageAccounts/stexamplestg0001"
    }
  }
}

variables {
  environment          = "staging"
  org_profile          = "foundation"
  org_owner            = "platform-foundation"
  location             = "malaysiawest"
  resource_group_name  = "rg-example-platform-staging"
  tenant_id            = "00000000-0000-4000-8000-000000000001"
  vnet_name            = "vnet-example-staging"
  key_vault_name       = "kv-example-stg-0001"
  encryption_key_name  = "platform-data-cmk"
  instance_name        = "pg-example-staging-0001"
  storage_account_name = "stexamplestg0001"
}

run "staging_plan_valid" {
  command = plan

  assert {
    condition     = azurerm_postgresql_flexible_server.this.public_network_access_enabled == false
    error_message = "managed Postgres must keep public_network_access_enabled = false"
  }

  assert {
    condition     = azurerm_postgresql_flexible_server_configuration.require_secure_transport.value == "on"
    error_message = "managed Postgres must enforce require_secure_transport = on"
  }

  assert {
    condition     = azurerm_key_vault.this.purge_protection_enabled == true
    error_message = "Key Vault must enforce purge_protection_enabled = true"
  }

  assert {
    condition     = azurerm_key_vault.this.public_network_access_enabled == false
    error_message = "Key Vault must keep public_network_access_enabled = false"
  }

  assert {
    condition     = azurerm_storage_account.this.public_network_access_enabled == false
    error_message = "Storage Account must keep public_network_access_enabled = false"
  }

  assert {
    condition     = azurerm_storage_account.this.immutability_policy[0].period_since_creation_in_days == 90
    error_message = "Storage Account immutability retention must default to 90 days"
  }

  assert {
    condition     = azurerm_storage_account.this.account_replication_type == "LRS"
    error_message = "staging Storage Account should use LRS replication"
  }
}

run "production_plan_valid" {
  command = plan

  variables {
    environment                     = "production"
    resource_group_name             = "rg-example-platform-prod"
    vnet_name                       = "vnet-example-prod"
    key_vault_name                  = "kv-example-prd-0001"
    instance_name                   = "pg-example-prod-0001"
    storage_account_name            = "stexampleprd0001"
    postgres_high_availability_mode = "ZoneRedundant"
    immutability_policy_state       = "Locked"
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.this.high_availability[0].mode == "ZoneRedundant"
    error_message = "production managed Postgres must use ZoneRedundant HA"
  }

  assert {
    condition     = azurerm_storage_account.this.account_replication_type == "ZRS"
    error_message = "production Storage Account must use ZRS replication"
  }

  assert {
    condition     = azurerm_storage_account.this.immutability_policy[0].state == "Locked"
    error_message = "production Storage Account must use a Locked immutability policy"
  }

  assert {
    condition     = output.compliance_facts.global.cloud.database.multiZone == true
    error_message = "production compliance_facts must expose global.cloud.database.multiZone = true"
  }

  assert {
    condition     = output.compliance_facts.global.cloud.database.rpoMinutes == 5
    error_message = "production compliance_facts must expose global.cloud.database.rpoMinutes = 5"
  }

  assert {
    condition     = output.compliance_facts.global.cloud.database.rtoMinutes == 30
    error_message = "production compliance_facts must expose global.cloud.database.rtoMinutes = 30"
  }
}

run "staging_single_zone_plan_valid" {
  command = plan

  variables {
    environment          = "staging"
    postgres_multi_zone  = false
    database_rpo_minutes = 60
    database_rto_minutes = 240
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.this.high_availability[0].mode == "SameZone"
    error_message = "staging with postgres_multi_zone = false should derive SameZone HA"
  }

  assert {
    condition     = output.compliance_facts.global.cloud.database.multiZone == false
    error_message = "staging compliance_facts must expose global.cloud.database.multiZone = false"
  }

  assert {
    condition     = output.compliance_facts.global.cloud.database.rpoMinutes == 60
    error_message = "staging compliance_facts must expose global.cloud.database.rpoMinutes = 60"
  }

  assert {
    condition     = output.compliance_facts.global.cloud.database.rtoMinutes == 240
    error_message = "staging compliance_facts must expose global.cloud.database.rtoMinutes = 240"
  }
}

# --- Negative tests: public network access ---

run "neg_refuse_postgres_public_network_access" {
  command = plan

  variables {
    postgres_public_network_access_enabled = true
  }

  expect_failures = [
    var.postgres_public_network_access_enabled,
  ]
}

run "neg_refuse_storage_public_network_access" {
  command = plan

  variables {
    storage_public_network_access_enabled = true
  }

  expect_failures = [
    var.storage_public_network_access_enabled,
  ]
}

run "neg_refuse_key_vault_public_network_access" {
  command = plan

  variables {
    key_vault_public_network_access_enabled = true
  }

  expect_failures = [
    var.key_vault_public_network_access_enabled,
  ]
}

# --- Negative tests: missing encryption key ---

run "neg_refuse_missing_encryption_key" {
  command = plan

  variables {
    encryption_key_name = ""
  }

  expect_failures = [
    var.encryption_key_name,
  ]
}

# --- Negative tests: short retention ---

run "neg_refuse_short_storage_retention" {
  command = plan

  variables {
    retention_days = 14
  }

  expect_failures = [
    var.retention_days,
  ]
}

run "neg_refuse_short_key_vault_retention" {
  command = plan

  variables {
    key_vault_soft_delete_retention_days = 7
  }

  expect_failures = [
    var.key_vault_soft_delete_retention_days,
  ]
}

# --- Negative tests: Key Vault purge protection & production HA/immutability ---

run "neg_refuse_disabled_purge_protection" {
  command = plan

  variables {
    key_vault_purge_protection_enabled = false
  }

  expect_failures = [
    var.key_vault_purge_protection_enabled,
  ]
}

run "neg_refuse_production_same_zone_ha" {
  command = plan

  variables {
    environment                     = "production"
    postgres_high_availability_mode = "SameZone"
  }

  expect_failures = [
    azurerm_postgresql_flexible_server.this,
  ]
}

run "neg_refuse_production_unlocked_immutability" {
  command = plan

  variables {
    environment               = "production"
    immutability_policy_state = "Unlocked"
  }

  expect_failures = [
    azurerm_storage_account.this,
  ]
}

# --- Negative tests: environment and profile ---

run "neg_refuse_local_environment" {
  command = plan

  variables {
    environment = "local"
  }

  expect_failures = [
    var.environment,
  ]
}

run "neg_refuse_sandbox_profile" {
  command = plan

  variables {
    org_profile = "sandbox"
  }

  expect_failures = [
    var.org_profile,
  ]
}

# --- Edge protection ---

run "edge_waf_policy" {
  command = plan

  assert {
    condition     = length(azurerm_web_application_firewall_policy.edge) == 1 && azurerm_web_application_firewall_policy.edge[0].policy_settings[0].mode == "Prevention"
    error_message = "a WAF policy in Prevention mode must be planned by default"
  }

  assert {
    condition     = azurerm_private_endpoint.key_vault.private_service_connection[0].is_manual_connection == false
    error_message = "platform services must stay behind private endpoints"
  }
}

run "neg_refuse_waf_detection_mode" {
  command = plan

  variables {
    waf_mode = "Detection"
  }

  expect_failures = [
    var.waf_mode,
  ]
}

run "neg_refuse_waf_rate_limit_too_low" {
  command = plan

  variables {
    waf_rate_limit_per_minute = 1
  }

  expect_failures = [
    var.waf_rate_limit_per_minute,
  ]
}

# --- Negative tests: multi-zone production & RPO/RTO tier targets (row 58) ---

run "neg_refuse_production_multi_zone_false" {
  command = plan

  variables {
    environment         = "production"
    postgres_multi_zone = false
  }

  expect_failures = [
    azurerm_postgresql_flexible_server.this,
  ]
}

run "neg_refuse_production_rpo_above_target" {
  command = plan

  variables {
    environment          = "production"
    database_rpo_minutes = 10
  }

  expect_failures = [
    azurerm_postgresql_flexible_server.this,
  ]
}

run "neg_refuse_production_rto_above_target" {
  command = plan

  variables {
    environment          = "production"
    database_rto_minutes = 90
  }

  expect_failures = [
    azurerm_postgresql_flexible_server.this,
  ]
}

run "neg_refuse_staging_rpo_above_target" {
  command = plan

  variables {
    environment          = "staging"
    database_rpo_minutes = 120
  }

  expect_failures = [
    azurerm_postgresql_flexible_server.this,
  ]
}

run "neg_refuse_staging_rto_above_target" {
  command = plan

  variables {
    environment          = "staging"
    database_rto_minutes = 300
  }

  expect_failures = [
    azurerm_postgresql_flexible_server.this,
  ]
}

run "neg_refuse_zero_rpo_minutes" {
  command = plan

  variables {
    database_rpo_minutes = 0
  }

  expect_failures = [
    var.database_rpo_minutes,
  ]
}

run "neg_refuse_zero_rto_minutes" {
  command = plan

  variables {
    database_rto_minutes = 0
  }

  expect_failures = [
    var.database_rto_minutes,
  ]
}

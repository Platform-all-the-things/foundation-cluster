output "resource_group_name" {
  description = "Azure resource group name."
  value       = azurerm_resource_group.this.name
}

output "vnet_id" {
  description = "Private virtual network resource ID."
  value       = azurerm_virtual_network.this.id
}

output "postgres_subnet_id" {
  description = "Delegated PostgreSQL subnet ID."
  value       = azurerm_subnet.postgres.id
}

output "private_endpoints_subnet_id" {
  description = "Private endpoints subnet ID."
  value       = azurerm_subnet.private_endpoints.id
}

output "key_vault_id" {
  description = "Azure Key Vault resource ID."
  value       = azurerm_key_vault.this.id
}

output "key_vault_uri" {
  description = "Azure Key Vault URI."
  value       = azurerm_key_vault.this.vault_uri
}

output "encryption_key_id" {
  description = "Customer-managed encryption key ID in Key Vault."
  value       = azurerm_key_vault_key.platform.id
}

output "instance_name" {
  description = "Managed PostgreSQL Flexible Server name."
  value       = azurerm_postgresql_flexible_server.this.name
}

output "postgres_fqdn" {
  description = "Private FQDN wired into charts/shared-postgres external mode."
  value       = azurerm_postgresql_flexible_server.this.fqdn
}

output "sslmode" {
  description = "Required libpq sslmode matching charts/shared-postgres external contract."
  value       = "require"
}

output "databases" {
  description = "Logical database names provisioned inside the Flexible Server."
  value       = sort(keys(azurerm_postgresql_flexible_server_database.db))
}

output "storage_account_name" {
  description = "Object storage account name."
  value       = azurerm_storage_account.this.name
}

output "storage_container_name" {
  description = "Immutable blob container name."
  value       = azurerm_storage_container.audit.name
}

output "compliance_facts" {
  description = "Rendered facts structure matching scripts/check_compliance.py (global.cloud.database.{multiZone,rpoMinutes,rtoMinutes}, region, keys)."
  value = {
    global = {
      cloud = {
        provider = "aks"
        region   = azurerm_resource_group.this.location
        keys = {
          customerManaged = true
          rotationDays    = 365
        }
        database = {
          multiZone  = local.effective_multi_zone
          rpoMinutes = var.database_rpo_minutes
          rtoMinutes = var.database_rto_minutes
        }
      }
    }
  }
}

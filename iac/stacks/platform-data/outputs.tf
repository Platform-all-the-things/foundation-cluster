output "postgres_instance_name" {
  description = "Managed PostgreSQL instance name."
  value       = module.managed_postgres.instance_name
}

output "postgres_sslmode" {
  description = "Required TLS sslmode for shared-postgres external mode."
  value       = module.managed_postgres.sslmode
}

output "postgres_databases" {
  description = "Managed PostgreSQL logical databases."
  value       = module.managed_postgres.databases
}

output "storage_bucket_name" {
  description = "Managed object storage bucket name."
  value       = module.object_storage.bucket_name
}

output "storage_retention_days" {
  description = "Configured object retention period in days."
  value       = module.object_storage.retention_days
}

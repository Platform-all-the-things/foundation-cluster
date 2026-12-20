output "instance_name" {
  description = "Managed PostgreSQL instance name."
  value       = google_sql_database_instance.this.name
}

output "connection_name" {
  description = "Cloud SQL connection identifier."
  value       = google_sql_database_instance.this.connection_name
}

output "private_ip_address" {
  description = "Private IP address wired into charts/shared-postgres external mode."
  value       = google_sql_database_instance.this.private_ip_address
}

output "sslmode" {
  description = "Required libpq sslmode matching charts/shared-postgres external contract."
  value       = "require"
}

output "databases" {
  description = "Logical database names provisioned inside the instance."
  value       = sort(keys(google_sql_database.db))
}

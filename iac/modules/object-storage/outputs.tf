output "bucket_name" {
  description = "Provisioned object storage bucket name."
  value       = google_storage_bucket.this.name
}

output "bucket_url" {
  description = "Cloud storage bucket URI."
  value       = google_storage_bucket.this.url
}

output "location" {
  description = "Cloud storage bucket location."
  value       = google_storage_bucket.this.location
}

output "retention_days" {
  description = "Configured object retention period in days."
  value       = var.retention_days
}

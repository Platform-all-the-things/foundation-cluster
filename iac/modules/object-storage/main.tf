locals {
  labels = {
    org_profile = var.org_profile
    org_owner   = var.org_owner
    org_repo    = var.org_repo
    environment = var.environment
  }
}

resource "google_storage_bucket" "this" {
  name                        = var.bucket_name
  location                    = var.location
  storage_class               = "STANDARD"
  uniform_bucket_level_access = var.uniform_bucket_level_access
  public_access_prevention    = var.public_access_prevention
  force_destroy               = var.force_destroy
  labels                      = local.labels

  versioning {
    enabled = var.versioning_enabled
  }

  retention_policy {
    retention_period = var.retention_days * 86400
  }

  soft_delete_policy {
    retention_duration_seconds = 604800
  }
}

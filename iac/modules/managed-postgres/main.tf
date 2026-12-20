locals {
  labels = {
    org_profile = var.org_profile
    org_owner   = var.org_owner
    org_repo    = var.org_repo
    environment = var.environment
  }
}

resource "google_sql_database_instance" "this" {
  name                = var.instance_name
  region              = var.region
  database_version    = var.postgres_version
  deletion_protection = var.deletion_protection

  settings {
    tier              = var.tier
    availability_type = var.environment == "production" ? "REGIONAL" : "ZONAL"
    disk_autoresize   = true
    user_labels       = local.labels

    ip_configuration {
      ipv4_enabled    = var.public_ipv4_enabled
      private_network = var.private_network_self_link
      ssl_mode        = var.ssl_mode
    }

    backup_configuration {
      enabled                        = var.backup_enabled
      point_in_time_recovery_enabled = var.backup_enabled
      transaction_log_retention_days = var.environment == "production" ? 7 : 3
    }
  }

  lifecycle {
    precondition {
      condition     = var.environment != "production" || var.deletion_protection
      error_message = "production managed PostgreSQL requires deletion_protection = true."
    }
  }
}

resource "google_sql_database" "db" {
  for_each = toset(var.databases)

  name     = each.value
  instance = google_sql_database_instance.this.name
}

mock_provider "google" {}

variables {
  environment               = "staging"
  org_profile               = "foundation"
  org_owner                 = "platform-foundation"
  instance_name             = "platform-staging-pg"
  region                    = "asia-southeast1"
  private_network_self_link = "projects/example-platform-staging-0000/global/networks/platform-vpc"
}

run "staging_plan_valid" {
  command = plan

  assert {
    condition     = google_sql_database_instance.this.settings[0].ip_configuration[0].ipv4_enabled == false
    error_message = "managed Postgres must keep ipv4_enabled = false"
  }

  assert {
    condition     = google_sql_database_instance.this.settings[0].ip_configuration[0].ssl_mode == "ENCRYPTED_ONLY"
    error_message = "managed Postgres must enforce ENCRYPTED_ONLY ssl_mode"
  }
}

run "production_plan_valid" {
  command = plan

  variables {
    environment         = "production"
    instance_name       = "platform-prod-pg"
    deletion_protection = true
  }

  assert {
    condition     = google_sql_database_instance.this.settings[0].availability_type == "REGIONAL"
    error_message = "production managed Postgres must use REGIONAL availability"
  }
}

run "neg_refuse_unencrypted_postgres" {
  command = plan

  variables {
    ssl_mode = "ALLOW_UNENCRYPTED_AND_ENCRYPTED"
  }

  expect_failures = [
    var.ssl_mode,
  ]
}

run "neg_refuse_public_ipv4_postgres" {
  command = plan

  variables {
    public_ipv4_enabled = true
  }

  expect_failures = [
    var.public_ipv4_enabled,
  ]
}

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

run "neg_refuse_production_without_deletion_protection" {
  command = plan

  variables {
    environment         = "production"
    deletion_protection = false
  }

  expect_failures = [
    google_sql_database_instance.this,
  ]
}

run "neg_refuse_bad_database_name" {
  command = plan

  variables {
    databases = ["Bad-Name"]
  }

  expect_failures = [
    var.databases,
  ]
}

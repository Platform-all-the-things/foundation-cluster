mock_provider "google" {}

run "staging_stack_plan_valid" {
  command = plan

  variables {
    project_id                = "example-platform-staging-0000"
    region                    = "asia-southeast1"
    environment               = "staging"
    private_network_self_link = "projects/example-platform-staging-0000/global/networks/platform-vpc"
    postgres_instance_name    = "platform-staging-pg"
    storage_bucket_name       = "example-platform-staging-artifacts-0000"
    storage_retention_days    = 90
  }

  assert {
    condition     = output.postgres_sslmode == "require"
    error_message = "stack must output postgres_sslmode = require"
  }

  assert {
    condition     = output.storage_retention_days == 90
    error_message = "stack retention_days must match input"
  }
}

run "production_stack_plan_valid" {
  command = plan

  variables {
    project_id                   = "example-platform-prod-0000"
    region                       = "asia-southeast1"
    environment                  = "production"
    private_network_self_link    = "projects/example-platform-prod-0000/global/networks/platform-vpc"
    postgres_instance_name       = "platform-prod-pg"
    postgres_deletion_protection = true
    storage_bucket_name          = "example-platform-prod-artifacts-0000"
    storage_retention_days       = 365
  }

  assert {
    condition     = output.postgres_instance_name == "platform-prod-pg"
    error_message = "production instance name mismatch"
  }
}

run "neg_refuse_invalid_project_id" {
  command = plan

  variables {
    project_id = "INVALID_PROJECT_ID"
  }

  expect_failures = [
    var.project_id,
  ]
}

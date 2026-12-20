mock_provider "google" {}

variables {
  environment = "staging"
  org_profile = "foundation"
  org_owner   = "platform-foundation"
  bucket_name = "example-platform-staging-artifacts-0000"
  location    = "ASIA-SOUTHEAST1"
}

run "staging_bucket_plan_valid" {
  command = plan

  assert {
    condition     = google_storage_bucket.this.public_access_prevention == "enforced"
    error_message = "bucket must enforce public_access_prevention"
  }

  assert {
    condition     = google_storage_bucket.this.uniform_bucket_level_access == true
    error_message = "bucket must enforce uniform_bucket_level_access"
  }
}

run "neg_refuse_public_bucket" {
  command = plan

  variables {
    public_access_prevention = "inherited"
  }

  expect_failures = [
    var.public_access_prevention,
  ]
}

run "neg_refuse_legacy_bucket_acls" {
  command = plan

  variables {
    uniform_bucket_level_access = false
  }

  expect_failures = [
    var.uniform_bucket_level_access,
  ]
}

run "neg_refuse_force_destroy_bucket" {
  command = plan

  variables {
    force_destroy = true
  }

  expect_failures = [
    var.force_destroy,
  ]
}

run "neg_refuse_short_retention" {
  command = plan

  variables {
    retention_days = 7
  }

  expect_failures = [
    var.retention_days,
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

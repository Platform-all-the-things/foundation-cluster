mock_provider "aws" {
  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:ap-southeast-1:000000000000:key/00000000-0000-4000-8000-000000000001"
      key_id = "00000000-0000-4000-8000-000000000001"
    }
  }
}

variables {
  environment   = "staging"
  org_profile   = "foundation"
  org_owner     = "platform-foundation"
  region        = "ap-southeast-1"
  kms_key_alias = "alias/example-platform-staging-cmk"
  instance_name = "pg-example-staging-0001"
  bucket_name   = "example-platform-staging-audit-0001"
}

run "staging_plan_valid" {
  command = plan

  assert {
    condition     = aws_db_instance.this.publicly_accessible == false
    error_message = "managed RDS Postgres must keep publicly_accessible = false"
  }

  assert {
    condition     = aws_db_instance.this.storage_encrypted == true
    error_message = "managed RDS Postgres must enforce storage_encrypted = true"
  }

  assert {
    condition     = aws_kms_key.platform.enable_key_rotation == true
    error_message = "KMS key must enforce enable_key_rotation = true"
  }

  assert {
    condition     = aws_s3_bucket.this.object_lock_enabled == true
    error_message = "S3 bucket must enable Object Lock"
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.this.block_public_acls == true && aws_s3_bucket_public_access_block.this.restrict_public_buckets == true
    error_message = "S3 bucket must block all public access"
  }

  assert {
    condition     = aws_s3_bucket_object_lock_configuration.this.rule[0].default_retention[0].days == 90
    error_message = "S3 Object Lock default retention must default to 90 days"
  }
}

run "production_plan_valid" {
  command = plan

  variables {
    environment         = "production"
    kms_key_alias       = "alias/example-platform-prod-cmk"
    instance_name       = "pg-example-prod-0001"
    bucket_name         = "example-platform-prod-audit-0001"
    multi_az            = true
    deletion_protection = true
    object_lock_mode    = "COMPLIANCE"
  }

  assert {
    condition     = aws_db_instance.this.multi_az == true
    error_message = "production managed RDS Postgres must enable Multi-AZ"
  }

  assert {
    condition     = aws_db_instance.this.deletion_protection == true
    error_message = "production managed RDS Postgres must enable deletion protection"
  }

  assert {
    condition     = aws_s3_bucket_object_lock_configuration.this.rule[0].default_retention[0].mode == "COMPLIANCE"
    error_message = "production S3 Object Lock must use COMPLIANCE mode"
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

run "staging_single_az_plan_valid" {
  command = plan

  variables {
    environment          = "staging"
    multi_az             = false
    database_rpo_minutes = 60
    database_rto_minutes = 240
  }

  assert {
    condition     = aws_db_instance.this.multi_az == false
    error_message = "staging should allow multi_az = false"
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

run "neg_refuse_rds_public_access" {
  command = plan

  variables {
    publicly_accessible = true
  }

  expect_failures = [
    var.publicly_accessible,
  ]
}

run "neg_refuse_s3_public_access" {
  command = plan

  variables {
    block_public_access = false
  }

  expect_failures = [
    var.block_public_access,
  ]
}

# --- Negative tests: missing encryption key / disabled encryption ---

run "neg_refuse_missing_encryption_key" {
  command = plan

  variables {
    kms_key_alias = ""
  }

  expect_failures = [
    var.kms_key_alias,
  ]
}

run "neg_refuse_unencrypted_rds" {
  command = plan

  variables {
    storage_encrypted = false
  }

  expect_failures = [
    var.storage_encrypted,
  ]
}

run "neg_refuse_disabled_kms_rotation" {
  command = plan

  variables {
    kms_enable_key_rotation = false
  }

  expect_failures = [
    var.kms_enable_key_rotation,
  ]
}

# --- Negative tests: short retention ---

run "neg_refuse_short_s3_retention" {
  command = plan

  variables {
    retention_days = 14
  }

  expect_failures = [
    var.retention_days,
  ]
}

run "neg_refuse_short_kms_deletion_window" {
  command = plan

  variables {
    kms_deletion_window_in_days = 7
  }

  expect_failures = [
    var.kms_deletion_window_in_days,
  ]
}

# --- Negative tests: production HA, deletion protection, Object Lock, force_destroy ---

run "neg_refuse_production_single_az" {
  command = plan

  variables {
    environment = "production"
    multi_az    = false
  }

  expect_failures = [
    aws_db_instance.this,
  ]
}

run "neg_refuse_production_without_deletion_protection" {
  command = plan

  variables {
    environment         = "production"
    deletion_protection = false
  }

  expect_failures = [
    aws_db_instance.this,
  ]
}

run "neg_refuse_production_governance_object_lock" {
  command = plan

  variables {
    environment      = "production"
    object_lock_mode = "GOVERNANCE"
  }

  expect_failures = [
    aws_s3_bucket_object_lock_configuration.this,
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

# --- Edge protection and private egress ---

run "edge_waf_and_private_endpoints" {
  command = plan

  assert {
    condition     = length(aws_wafv2_web_acl.edge) == 1 && aws_wafv2_web_acl.edge[0].scope == "REGIONAL"
    error_message = "a regional WAF web ACL must be planned by default"
  }

  assert {
    condition     = length(aws_vpc_endpoint.interface) == 5 && alltrue([for e in aws_vpc_endpoint.interface : e.private_dns_enabled == true])
    error_message = "interface endpoints must use private DNS"
  }

  assert {
    condition     = length(aws_security_group.private_endpoints.egress) == 0
    error_message = "the endpoint security group must have no egress rules"
  }
}

run "neg_refuse_internet_egress" {
  command = plan

  variables {
    allow_internet_egress = true
  }

  expect_failures = [
    var.allow_internet_egress,
  ]
}

run "neg_refuse_waf_rate_limit_too_low" {
  command = plan

  variables {
    waf_rate_limit_per_5min = 10
  }

  expect_failures = [
    var.waf_rate_limit_per_5min,
  ]
}

# --- Negative tests: RPO/RTO tier targets (row 58) ---

run "neg_refuse_production_rpo_above_target" {
  command = plan

  variables {
    environment          = "production"
    database_rpo_minutes = 10
  }

  expect_failures = [
    aws_db_instance.this,
  ]
}

run "neg_refuse_production_rto_above_target" {
  command = plan

  variables {
    environment          = "production"
    database_rto_minutes = 90
  }

  expect_failures = [
    aws_db_instance.this,
  ]
}

run "neg_refuse_staging_rpo_above_target" {
  command = plan

  variables {
    environment          = "staging"
    database_rpo_minutes = 120
  }

  expect_failures = [
    aws_db_instance.this,
  ]
}

run "neg_refuse_staging_rto_above_target" {
  command = plan

  variables {
    environment          = "staging"
    database_rto_minutes = 300
  }

  expect_failures = [
    aws_db_instance.this,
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

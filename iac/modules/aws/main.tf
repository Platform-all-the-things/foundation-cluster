locals {
  tags = {
    org_profile = var.org_profile
    org_owner   = var.org_owner
    org_repo    = var.org_repo
    environment = var.environment
  }
}

# --- Private Networking Skeleton ---

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.tags, {
    Name = "${var.instance_name}-vpc"
  })
}

resource "aws_subnet" "private" {
  count = length(var.private_subnet_cidrs)

  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.private_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index % length(var.availability_zones)]
  map_public_ip_on_launch = false

  tags = merge(local.tags, {
    Name = "${var.instance_name}-private-${count.index + 1}"
  })
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id

  tags = merge(local.tags, {
    Name = "${var.instance_name}-private-rt"
  })
}

resource "aws_route_table_association" "private" {
  count = length(aws_subnet.private)

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]

  tags = merge(local.tags, {
    Name = "${var.instance_name}-s3-endpoint"
  })
}

resource "aws_db_subnet_group" "postgres" {
  name       = "${var.instance_name}-subnets"
  subnet_ids = aws_subnet.private[*].id
  tags       = local.tags
}

resource "aws_security_group" "postgres" {
  name        = "${var.instance_name}-pg-sg"
  description = "Private-only PostgreSQL access from within the platform VPC."
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "PostgreSQL from VPC CIDR only"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = local.tags
}

# --- KMS Key with Annual Rotation ---

# nosemgrep: terraform.aws.security.aws-kms-no-rotation.aws-kms-no-rotation -- rotation comes from var.kms_enable_key_rotation, whose validation only accepts true (tofu test covers the refusal)
resource "aws_kms_key" "platform" {
  description             = "Customer-managed KMS key for ${var.instance_name} and ${var.bucket_name}"
  enable_key_rotation     = var.kms_enable_key_rotation
  deletion_window_in_days = var.kms_deletion_window_in_days
  tags                    = local.tags
}

resource "aws_kms_alias" "platform" {
  name          = var.kms_key_alias
  target_key_id = aws_kms_key.platform.key_id
}

# --- Managed PostgreSQL (RDS Multi-AZ) ---

resource "aws_db_parameter_group" "postgres" {
  name   = "${var.instance_name}-pg-params"
  family = "postgres${split(".", var.postgres_version)[0]}"
  tags   = local.tags

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}

resource "aws_db_instance" "this" {
  identifier                          = var.instance_name
  engine                              = "postgres"
  engine_version                      = var.postgres_version
  instance_class                      = var.instance_class
  allocated_storage                   = var.allocated_storage_gb
  storage_type                        = "gp3"
  storage_encrypted                   = var.storage_encrypted
  kms_key_id                          = aws_kms_key.platform.arn
  db_name                             = var.initial_database_name
  username                            = "pgadmin"
  manage_master_user_password         = true
  iam_database_authentication_enabled = true
  publicly_accessible                 = var.publicly_accessible
  multi_az                            = var.multi_az
  db_subnet_group_name                = aws_db_subnet_group.postgres.name
  vpc_security_group_ids              = [aws_security_group.postgres.id]
  parameter_group_name                = aws_db_parameter_group.postgres.name
  backup_retention_period             = var.backup_retention_period
  deletion_protection                 = var.deletion_protection
  skip_final_snapshot                 = false
  final_snapshot_identifier           = "${var.instance_name}-final"
  auto_minor_version_upgrade          = true
  enabled_cloudwatch_logs_exports     = ["postgresql", "upgrade"]
  tags                                = local.tags

  lifecycle {
    precondition {
      condition     = var.environment != "production" || var.multi_az
      error_message = "production managed PostgreSQL requires multi_az = true (multiZone must not be false)."
    }
    precondition {
      condition     = var.environment != "production" || var.deletion_protection
      error_message = "production managed PostgreSQL requires deletion_protection = true."
    }
    precondition {
      condition     = var.database_rpo_minutes <= var.tier_rpo_targets_minutes[var.environment]
      error_message = "database_rpo_minutes (${var.database_rpo_minutes}) exceeds the ${var.environment} tier target (${var.tier_rpo_targets_minutes[var.environment]} minutes)."
    }
    precondition {
      condition     = var.database_rto_minutes <= var.tier_rto_targets_minutes[var.environment]
      error_message = "database_rto_minutes (${var.database_rto_minutes}) exceeds the ${var.environment} tier target (${var.tier_rto_targets_minutes[var.environment]} minutes)."
    }
  }
}

# --- S3 Bucket with Object Lock & KMS Encryption ---

resource "aws_s3_bucket" "this" {
  bucket              = var.bucket_name
  object_lock_enabled = true
  force_destroy       = var.force_destroy
  tags                = local.tags
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = var.block_public_access
  block_public_policy     = var.block_public_access
  ignore_public_acls      = var.block_public_access
  restrict_public_buckets = var.block_public_access
}

resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.platform.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_object_lock_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    default_retention {
      mode = var.object_lock_mode
      days = var.retention_days
    }
  }

  lifecycle {
    precondition {
      condition     = var.environment != "production" || var.object_lock_mode == "COMPLIANCE"
      error_message = "production S3 Object Lock requires COMPLIANCE retention mode."
    }
  }

  depends_on = [aws_s3_bucket_versioning.this]
}

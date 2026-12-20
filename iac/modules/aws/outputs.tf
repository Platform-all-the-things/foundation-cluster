output "vpc_id" {
  description = "Private VPC identifier."
  value       = aws_vpc.this.id
}

output "private_subnet_ids" {
  description = "Private subnet IDs used for managed data services."
  value       = aws_subnet.private[*].id
}

output "kms_key_arn" {
  description = "Customer-managed KMS key ARN."
  value       = aws_kms_key.platform.arn
}

output "instance_name" {
  description = "Managed RDS PostgreSQL instance identifier."
  value       = aws_db_instance.this.identifier
}

output "postgres_endpoint" {
  description = "Private RDS endpoint wired into charts/shared-postgres external mode."
  value       = aws_db_instance.this.address
}

output "sslmode" {
  description = "Required libpq sslmode matching charts/shared-postgres external contract."
  value       = "require"
}

output "bucket_name" {
  description = "S3 Object Lock bucket name."
  value       = aws_s3_bucket.this.bucket
}

output "bucket_arn" {
  description = "S3 Object Lock bucket ARN."
  value       = aws_s3_bucket.this.arn
}

output "waf_web_acl_arn" {
  description = "Regional WAF web ACL ARN (null when waf_enabled is false)."
  value       = try(aws_wafv2_web_acl.edge[0].arn, null)
}

output "compliance_facts" {
  description = "Rendered facts structure matching scripts/check_compliance.py (global.cloud.database.{multiZone,rpoMinutes,rtoMinutes}, region, keys)."
  value = {
    global = {
      cloud = {
        provider = "eks"
        region   = var.region
        keys = {
          customerManaged = true
          rotationDays    = 365
        }
        database = {
          multiZone  = var.multi_az
          rpoMinutes = var.database_rpo_minutes
          rtoMinutes = var.database_rto_minutes
        }
      }
    }
  }
}

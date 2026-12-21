# AWS Platform Data Plane Module (OpenTofu, Plan-Only)

OpenTofu module provisioning the AWS managed data plane in the same shape and
variable conventions as `iac/modules/managed-postgres`,
`iac/modules/object-storage`, and `iac/modules/azure`:

- **Private networking skeleton:** VPC, multi-AZ private subnets
  (`map_public_ip_on_launch = false`), private route table, S3 Gateway VPC
  endpoint, RDS DB subnet group, and VPC-only PostgreSQL security group.
- **KMS:** Customer-managed KMS key with annual key rotation enabled and a
  14-30 day deletion window, plus alias.
- **Managed PostgreSQL (RDS Multi-AZ):** Private subnets only
  (`publicly_accessible = false`), KMS storage encryption, Secrets
  Manager-managed master password (no static password), IAM DB auth,
  `rds.force_ssl = 1`, automated backups (>= 7 days), Multi-AZ + deletion
  protection mandatory in `production`, and tier-bounded
  `database_rpo_minutes` / `database_rto_minutes` targets.
- **Compliance facts output:** Exposes `compliance_facts` matching
  `scripts/check_compliance.py` (`global.cloud.database.multiZone`,
  `global.cloud.database.rpoMinutes`, `global.cloud.database.rtoMinutes`,
  `global.cloud.region`, and `global.cloud.keys`).
- **Object storage (S3 Object Lock):** Public access fully blocked, versioning
  enabled, KMS SSE with bucket keys, `force_destroy = false`, and Object Lock
  default retention (>= 30 days, `COMPLIANCE` mode mandatory in `production`).

## Verification

Runs plan-only without cloud credentials or `tofu apply`:

```bash
./scripts/iac-aws-validate.sh
```

Status remains `built not verified` until live AWS provisioning is approved.

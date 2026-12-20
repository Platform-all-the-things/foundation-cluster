# Azure Platform Data Plane Module (OpenTofu, Plan-Only)

OpenTofu module provisioning the Azure managed data plane in the same shape and
variable conventions as `iac/modules/managed-postgres` and
`iac/modules/object-storage`:

- **Private network skeleton:** Virtual Network, delegated PostgreSQL subnet,
  private endpoints subnet, and Private DNS zone link.
- **Key Vault:** RBAC-only, purge protection enabled, soft-delete retention
  (>= 30 days), public network access disabled, private endpoint, and an
  auto-rotating RSA-3072 customer-managed encryption key (CMK).
- **Managed PostgreSQL Flexible Server:** Private delegated subnet only, Entra
  ID authentication (no static password), TLS enforced
  (`require_secure_transport = on`), CMK encryption, `postgres_multi_zone` /
  `ZoneRedundant` HA (mandatory in `production`), and tier-bounded
  `database_rpo_minutes` / `database_rto_minutes` targets.
- **Compliance facts output:** Exposes `compliance_facts` matching
  `scripts/check_compliance.py` (`global.cloud.database.multiZone`,
  `global.cloud.database.rpoMinutes`, `global.cloud.database.rtoMinutes`,
  `global.cloud.region`, and `global.cloud.keys`).
- **Object storage:** Private-only Azure Storage Account (OAuth only, no shared
  access keys, TLS 1.2), blob versioning, account-level immutability policy
  (>= 30 days, `Locked` in `production`), CMK encryption, and private endpoint.

## Verification

Runs plan-only without cloud credentials or `tofu apply`:

```bash
./scripts/iac-azure-validate.sh
```

Status remains `built not verified` until live Azure provisioning is approved.

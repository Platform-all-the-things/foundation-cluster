# Platform Managed Data IaC (OpenTofu, Plan-Only Skeleton)

OpenTofu modules and stack skeleton for managed PostgreSQL and object storage
(capability row 5.1).

## Scope and Cloud Policy

- **Status:** `built not verified` (gated on cloud spend approval and target
  cloud account provisioning; no live `tofu apply` runs in CI or locally).
- **Credentials:** None. Every check in CI runs without provider credentials
  using `tofu fmt -check`, `tofu init -backend=false`, `tofu validate`, and
  `tofu test` with mocked providers (`mock_provider "google" {}`).
- **Naming:** All example project IDs, instance names, and bucket names are
  invented placeholders.

## Layout

| Path | Purpose |
|---|---|
| `modules/managed-postgres` | Managed PostgreSQL 17/18 module requiring encrypted-only TLS, private IP only, automated backups, and production deletion protection. |
| `modules/object-storage` | Object storage module enforcing uniform bucket-level access, public access prevention, object versioning, minimum retention, and `force_destroy = false`. |
| `stacks/platform-data` | Root stack composing both modules for `staging` and `production` tiers. |
| `stacks/platform-data/tests/policy.tftest.hcl` | Mock-provider plan tests covering positive plans and negative guard refusals for every security control. |

## Local Verification

```bash
scripts/iac-validate.sh
```

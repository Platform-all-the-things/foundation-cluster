# Data-Residency Compliance Checker

CI checker verifying that cloud adapter values, OpenTofu/IaC stack variables,
and service endpoints stay within the `residency.allowed_regions` allowlist
defined in the repository's unified `compliance-profile.yaml` format
(introduced alongside `scripts/check_compliance.py`).

## Layout

| Path | Purpose |
|---|---|
| `region-catalog.json` | Canonical catalog of recognised cloud and invented test region codes; unrecognised codes fail closed. |
| `check_data_residency.py` | CLI checker reading `residency.allowed_regions` from `compliance-profile.yaml` and verifying adapter values YAML, IaC stack variable files (`.tfvars.json`, `.yaml`, `.tf`), and service endpoints. |
| `tests/test_data_residency.py` | Positive and negative unit tests covering regions outside the allowlist, provider mismatches, missing/empty allowlists, unknown region codes, and invalid profiles. |

## Usage

```bash
python3 compliance/check_data_residency.py \
  --profile clients/sample/compliance-profile.yaml \
  --adapter clients/sample/adapters/aks/values.yaml \
  --iac-vars path/to/stack.tfvars.json \
  --endpoint https://pg.malaysiawest.postgres.database.azure.com
```

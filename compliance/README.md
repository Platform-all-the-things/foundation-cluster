# Data-Residency Compliance Profile & Checker

Schema and CI checker verifying that cloud adapter values, OpenTofu/IaC stack
variables, and service endpoints stay within a client's `allowed_regions`
allowlist.

## Layout

| Path | Purpose |
|---|---|
| `schema/compliance-profile.schema.json` | Draft 2020-12 JSON Schema for `compliance-profile.yaml` (`additionalProperties: false`, required non-empty `residency.allowed_regions`). |
| `region-catalog.json` | Canonical catalog of recognised cloud and invented test region codes; unrecognised codes fail closed. |
| `profiles/sample-compliance-profile.yaml` | Sample client profile with invented client metadata, a `regional-privacy-law` region set, and an `eu-data-sovereignty` region set. |
| `check_data_residency.py` | CLI checker validating the compliance profile and checking adapter values YAML, IaC stack variable files (`.tfvars.json`, `.yaml`, `.tf`), and endpoints against `allowed_regions`. |
| `tests/test_data_residency.py` | Positive and negative unit tests covering regions outside the allowlist, missing/empty allowlists, and unknown region codes. |

## Usage

```bash
python3 compliance/check_data_residency.py \
  --profile compliance/profiles/sample-compliance-profile.yaml \
  --adapter path/to/adapter-values.yaml \
  --iac-vars path/to/stack.tfvars.json \
  --endpoint https://pg.malaysiawest.postgres.database.azure.com
```

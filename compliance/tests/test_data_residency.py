"""Positive and negative tests for compliance-profile.yaml schema and data-residency checker."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

COMPLIANCE_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(COMPLIANCE_DIR))

from check_data_residency import (  # noqa: E402
    DEFAULT_CATALOG_PATH,
    DEFAULT_SCHEMA_PATH,
    evaluate_residency,
)

SAMPLE_PROFILE = COMPLIANCE_DIR / "profiles" / "sample-compliance-profile.yaml"


class DataResidencyTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmpdir.name)

    def tearDown(self) -> None:
        self._tmpdir.cleanup()

    def _write_yaml(self, name: str, data: dict) -> Path:
        path = self.tmp / name
        path.write_text(yaml.safe_dump(data, sort_keys=False), encoding="utf-8")
        return path

    def _write_json(self, name: str, data: dict) -> Path:
        path = self.tmp / name
        path.write_text(json.dumps(data, indent=2), encoding="utf-8")
        return path

    # --- Positive tests ---

    def test_sample_profile_and_allowed_inputs_pass(self) -> None:
        adapter = self._write_yaml(
            "aks-values.yaml",
            {
                "global": {
                    "cloud": {
                        "provider": "aks",
                        "region": "malaysiawest",
                        "database": {
                            "host": "pg-example.malaysiawest.postgres.database.azure.com",
                        },
                    }
                }
            },
        )
        iac_vars = self._write_json(
            "stack.tfvars.json",
            {
                "location": "malaysiawest",
                "availability_zones": ["ap-southeast-5a", "ap-southeast-5b"],
                "vault_endpoint": "https://kv-01.meridian-west.vault.example.invalid",
            },
        )

        ok, errors = evaluate_residency(
            profile_path=SAMPLE_PROFILE,
            adapters=[adapter],
            iac_vars=[iac_vars],
            endpoints=[
                "https://pg-01.malaysiawest.postgres.database.azure.com",
                "db-01.ap-southeast-5.rds.amazonaws.com",
                "https://kv-01.meridian-west.vault.example.invalid",
            ],
        )
        self.assertTrue(ok, f"expected pass, got errors: {errors}")

    def test_eu_style_profile_set_passes(self) -> None:
        eu_profile = self._write_yaml(
            "eu-profile.yaml",
            {
                "apiVersion": "compliance.platform.example/v1",
                "kind": "ComplianceProfile",
                "metadata": {
                    "name": "borealis-eu-residency",
                    "client": "nordic-borealis-example",
                    "framework": "eu-data-sovereignty-baseline",
                },
                "region_sets": {
                    "eu-data-sovereignty": {
                        "description": "EU-style residency regions",
                        "regions": ["westeurope", "eu-central-1", "europe-west3", "borealis-central"],
                    }
                },
                "residency": {
                    "active_set": "eu-data-sovereignty",
                    "allowed_regions": ["westeurope", "eu-central-1", "europe-west3", "borealis-central"],
                    "allow_local_dev": False,
                    "enforce_endpoints": True,
                },
            },
        )
        adapter = self._write_yaml(
            "gke-eu.yaml",
            {
                "global": {
                    "cloud": {
                        "provider": "gke",
                        "region": "europe-west3",
                    }
                }
            },
        )
        iac_vars = self._write_json(
            "eu.tfvars.json",
            {
                "region": "eu-central-1",
                "availability_zones": ["eu-central-1a", "eu-central-1b"],
            },
        )
        ok, errors = evaluate_residency(
            profile_path=eu_profile,
            adapters=[adapter],
            iac_vars=[iac_vars],
            endpoints=["https://audit.s3.eu-central-1.amazonaws.com"],
        )
        self.assertTrue(ok, f"expected EU profile to pass, got: {errors}")

    # --- Negative tests: region outside allowlist ---

    def test_neg_adapter_region_outside_allowlist(self) -> None:
        adapter = self._write_yaml(
            "bad-adapter.yaml",
            {
                "global": {
                    "cloud": {
                        "provider": "eks",
                        "region": "us-east-1",
                    }
                }
            },
        )
        ok, errors = evaluate_residency(profile_path=SAMPLE_PROFILE, adapters=[adapter])
        self.assertFalse(ok)
        self.assertTrue(any("region_outside_allowlist" in e and "us-east-1" in e for e in errors), errors)

    def test_neg_iac_stack_variable_outside_allowlist(self) -> None:
        iac_vars = self._write_json(
            "bad-iac.tfvars.json",
            {
                "location": "westeurope",
                "availability_zones": ["us-east-1a", "us-east-1b"],
            },
        )
        ok, errors = evaluate_residency(profile_path=SAMPLE_PROFILE, iac_vars=[iac_vars])
        self.assertFalse(ok)
        self.assertTrue(any("region_outside_allowlist" in e and "westeurope" in e for e in errors), errors)
        self.assertTrue(any("region_outside_allowlist" in e and "us-east-1" in e for e in errors), errors)

    def test_neg_hcl_tf_variables_outside_allowlist(self) -> None:
        tf_vars = self.tmp / "variables.tf"
        tf_vars.write_text(
            'variable "region" {\n  type    = string\n  default = "asia-southeast1"\n}\n',
            encoding="utf-8",
        )
        ok, errors = evaluate_residency(profile_path=SAMPLE_PROFILE, iac_vars=[tf_vars])
        self.assertFalse(ok)
        self.assertTrue(any("region_outside_allowlist" in e and "asia-southeast1" in e for e in errors), errors)

    def test_neg_endpoint_outside_allowlist(self) -> None:
        ok, errors = evaluate_residency(
            profile_path=SAMPLE_PROFILE,
            endpoints=[
                "db-prod.us-east-1.rds.amazonaws.com",
                "https://pg-prod.westeurope.postgres.database.azure.com",
            ],
        )
        self.assertFalse(ok)
        self.assertTrue(any("region_outside_allowlist" in e and "us-east-1" in e for e in errors), errors)
        self.assertTrue(any("region_outside_allowlist" in e and "westeurope" in e for e in errors), errors)

    # --- Negative tests: missing allowlist ---

    def test_neg_missing_allowed_regions_key(self) -> None:
        bad_profile = self._write_yaml(
            "missing-allowlist.yaml",
            {
                "apiVersion": "compliance.platform.example/v1",
                "kind": "ComplianceProfile",
                "metadata": {
                    "name": "missing-allowlist-example",
                    "client": "acme-meridian-example",
                    "framework": "regional-privacy-law-baseline",
                },
                "residency": {
                    "allow_local_dev": False,
                },
            },
        )
        ok, errors = evaluate_residency(profile_path=bad_profile)
        self.assertFalse(ok)
        self.assertTrue(any("allowed_regions" in e for e in errors), errors)

    def test_neg_empty_allowed_regions_list(self) -> None:
        bad_profile = self._write_yaml(
            "empty-allowlist.yaml",
            {
                "apiVersion": "compliance.platform.example/v1",
                "kind": "ComplianceProfile",
                "metadata": {
                    "name": "empty-allowlist-example",
                    "client": "acme-meridian-example",
                    "framework": "regional-privacy-law-baseline",
                },
                "residency": {
                    "allowed_regions": [],
                },
            },
        )
        ok, errors = evaluate_residency(profile_path=bad_profile)
        self.assertFalse(ok)
        self.assertTrue(any("allowed_regions" in e for e in errors), errors)

    # --- Negative tests: unknown region code ---

    def test_neg_unknown_region_code_in_profile(self) -> None:
        bad_profile = self._write_yaml(
            "unknown-region-profile.yaml",
            {
                "apiVersion": "compliance.platform.example/v1",
                "kind": "ComplianceProfile",
                "metadata": {
                    "name": "unknown-region-example",
                    "client": "acme-meridian-example",
                    "framework": "regional-privacy-law-baseline",
                },
                "residency": {
                    "allowed_regions": ["atlantis-south9"],
                },
            },
        )
        ok, errors = evaluate_residency(profile_path=bad_profile)
        self.assertFalse(ok)
        self.assertTrue(any("unknown_region_code" in e and "atlantis-south9" in e for e in errors), errors)

    def test_neg_unknown_region_code_in_adapter_iac_and_endpoint(self) -> None:
        adapter = self._write_yaml(
            "unknown-adapter.yaml",
            {"global": {"cloud": {"provider": "aks", "region": "mars-central1"}}},
        )
        iac_vars = self._write_json("unknown-iac.tfvars.json", {"region": "narnia-west2"})
        ok, errors = evaluate_residency(
            profile_path=SAMPLE_PROFILE,
            adapters=[adapter],
            iac_vars=[iac_vars],
            endpoints=["db-01.jupiter-east1.rds.amazonaws.com"],
        )
        self.assertFalse(ok)
        self.assertTrue(any("unknown_region_code" in e and "mars-central1" in e for e in errors), errors)
        self.assertTrue(any("unknown_region_code" in e and "narnia-west2" in e for e in errors), errors)
        self.assertTrue(any("unknown_region_code" in e and "jupiter-east1" in e for e in errors), errors)

    # --- Negative test: schema rejects unknown top-level property ---

    def test_neg_schema_rejects_extra_property(self) -> None:
        bad_profile = self._write_yaml(
            "extra-prop.yaml",
            {
                "apiVersion": "compliance.platform.example/v1",
                "kind": "ComplianceProfile",
                "metadata": {
                    "name": "extra-prop-example",
                    "client": "acme-meridian-example",
                    "framework": "regional-privacy-law-baseline",
                },
                "residency": {
                    "allowed_regions": ["malaysiawest"],
                },
                "unexpected_field": True,
            },
        )
        ok, errors = evaluate_residency(
            profile_path=bad_profile,
            schema_path=DEFAULT_SCHEMA_PATH,
            catalog_path=DEFAULT_CATALOG_PATH,
        )
        self.assertFalse(ok)
        self.assertTrue(any("schema violation" in e for e in errors), errors)

    # --- CLI smoke check ---

    def test_cli_exit_codes(self) -> None:
        good = subprocess.run(
            [
                sys.executable,
                str(COMPLIANCE_DIR / "check_data_residency.py"),
                "--profile",
                str(SAMPLE_PROFILE),
                "--endpoint",
                "https://pg.malaysiawest.postgres.database.azure.com",
                "--json",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(good.returncode, 0, good.stderr)
        payload = json.loads(good.stdout)
        self.assertTrue(payload["ok"])

        bad = subprocess.run(
            [
                sys.executable,
                str(COMPLIANCE_DIR / "check_data_residency.py"),
                "--profile",
                str(SAMPLE_PROFILE),
                "--endpoint",
                "https://pg.us-east-1.rds.amazonaws.com",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("region_outside_allowlist", bad.stderr)


if __name__ == "__main__":
    unittest.main()

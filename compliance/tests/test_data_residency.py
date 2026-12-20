"""Positive and negative tests for unified compliance-profile.yaml data-residency checker."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

COMPLIANCE_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = COMPLIANCE_DIR.parent
sys.path.insert(0, str(COMPLIANCE_DIR))

from check_data_residency import (  # noqa: E402
    DEFAULT_CATALOG_PATH,
    evaluate_residency,
)

SAMPLE_PROFILE = REPO_ROOT / "clients" / "sample" / "compliance-profile.yaml"
ROOT_PROFILE = REPO_ROOT / "compliance-profile.yaml"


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
        sample_adapters = [
            REPO_ROOT / "clients" / "sample" / "adapters" / "gke" / "values.yaml",
            REPO_ROOT / "clients" / "sample" / "adapters" / "aks" / "values.yaml",
            REPO_ROOT / "clients" / "sample" / "adapters" / "eks" / "values.yaml",
        ]
        iac_vars = self._write_json(
            "stack.tfvars.json",
            {
                "location": "malaysiawest",
                "availability_zones": ["ap-southeast-5a", "ap-southeast-5b"],
                "postgres_endpoint": "https://pg-01.malaysiawest.postgres.database.azure.com",
            },
        )

        ok, errors = evaluate_residency(
            profile_path=SAMPLE_PROFILE,
            adapters=sample_adapters,
            iac_vars=[iac_vars],
            endpoints=[
                "https://pg-01.malaysiawest.postgres.database.azure.com",
                "db-01.ap-southeast-5.rds.amazonaws.com",
                "svc.asia-southeast1.sql.goog",
            ],
        )
        self.assertTrue(ok, f"expected pass, got errors: {errors}")

    def test_unenforced_root_profile_passes(self) -> None:
        ok, errors = evaluate_residency(
            profile_path=ROOT_PROFILE,
            endpoints=["db-01.us-east-1.rds.amazonaws.com"],
        )
        self.assertTrue(ok, f"expected enforce=false profile to pass, got: {errors}")

    def test_eu_style_unified_profile_passes(self) -> None:
        eu_profile = self._write_yaml(
            "eu-profile.yaml",
            {
                "version": 1,
                "name": "borealis-eu-residency",
                "residency": {
                    "enforce": True,
                    "allowed_regions": {
                        "gke": ["europe-west3"],
                        "aks": ["westeurope"],
                        "eks": ["eu-central-1"],
                    },
                },
                "availability": {},
                "keys": {"customer_managed": "required", "max_rotation_days": 365},
                "exceptions": [],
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

    def test_neg_adapter_provider_mismatch_refused(self) -> None:
        # ap-southeast-1 is allowed for eks, not aks
        adapter = self._write_yaml(
            "wrong-provider-adapter.yaml",
            {
                "global": {
                    "cloud": {
                        "provider": "aks",
                        "region": "ap-southeast-1",
                    }
                }
            },
        )
        ok, errors = evaluate_residency(profile_path=SAMPLE_PROFILE, adapters=[adapter])
        self.assertFalse(ok)
        self.assertTrue(any("region_outside_allowlist" in e and "ap-southeast-1" in e for e in errors), errors)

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
            'variable "region" {\n  type    = string\n  default = "europe-west3"\n}\n',
            encoding="utf-8",
        )
        ok, errors = evaluate_residency(profile_path=SAMPLE_PROFILE, iac_vars=[tf_vars])
        self.assertFalse(ok)
        self.assertTrue(any("region_outside_allowlist" in e and "europe-west3" in e for e in errors), errors)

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

    # --- Negative tests: missing or empty allowlist ---

    def test_neg_missing_allowed_regions_key(self) -> None:
        bad_profile = self._write_yaml(
            "missing-allowlist.yaml",
            {
                "version": 1,
                "name": "missing-allowlist-example",
                "residency": {
                    "enforce": True,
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
                "version": 1,
                "name": "empty-allowlist-example",
                "residency": {
                    "enforce": True,
                    "allowed_regions": {
                        "aks": [],
                    },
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
                "version": 1,
                "name": "unknown-region-example",
                "residency": {
                    "enforce": True,
                    "allowed_regions": {
                        "aks": ["atlantis-south9"],
                    },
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

    # --- Negative test: rejects unexpected top-level property ---

    def test_neg_profile_rejects_extra_property(self) -> None:
        bad_profile = self._write_yaml(
            "extra-prop.yaml",
            {
                "version": 1,
                "name": "extra-prop-example",
                "residency": {
                    "enforce": True,
                    "allowed_regions": {"aks": ["malaysiawest"]},
                },
                "unexpected_field": True,
            },
        )
        ok, errors = evaluate_residency(
            profile_path=bad_profile,
            catalog_path=DEFAULT_CATALOG_PATH,
        )
        self.assertFalse(ok)
        self.assertTrue(any("profile_invalid" in e for e in errors), errors)

    # --- CLI smoke check ---

    def test_cli_exit_codes(self) -> None:
        good = subprocess.run(
            [
                sys.executable,
                str(COMPLIANCE_DIR / "check_data_residency.py"),
                "--profile",
                str(SAMPLE_PROFILE),
                "--adapter",
                str(REPO_ROOT / "clients" / "sample" / "adapters" / "aks" / "values.yaml"),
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

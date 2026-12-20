"""Unit tests for compliance/check_rto_rpo.py against unified compliance-profile.yaml."""

from __future__ import annotations

import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "compliance"))
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import check_rto_rpo  # noqa: E402
import pitr_manifest  # noqa: E402

SAMPLE_PROFILE = REPO_ROOT / "clients" / "sample" / "compliance-profile.yaml"
FIXTURES = REPO_ROOT / "compliance" / "tests" / "fixtures"


class TestAvailabilityTargets(unittest.TestCase):
    def setUp(self) -> None:
        self.profile = check_rto_rpo.load_profile(SAMPLE_PROFILE)
        self.manifest = json.loads(
            (FIXTURES / "pitr-manifest-sample.json").read_text(encoding="utf-8")
        )

    def test_sample_profile_availability_valid(self) -> None:
        check_rto_rpo.validate_profile_availability(self.profile)

    def test_negative_profile_rejects_extra_property(self) -> None:
        bad = copy.deepcopy(self.profile)
        bad["availability"]["unexpected"] = 1
        with self.assertRaises(ValueError):
            check_rto_rpo.validate_profile_availability(bad)

    def test_negative_profile_rejects_missing_tier_target(self) -> None:
        bad = copy.deepcopy(self.profile)
        del bad["availability"]["rto_minutes"]["production"]
        drill = json.loads(
            (FIXTURES / "pitr-drill-pass-production.json").read_text(encoding="utf-8")
        )
        with self.assertRaises(ValueError):
            check_rto_rpo.evaluate_drill(bad, drill, manifest=self.manifest)

    def test_negative_production_looser_than_staging_refused(self) -> None:
        bad = copy.deepcopy(self.profile)
        bad["availability"]["rto_minutes"]["production"] = 480
        with self.assertRaises(ValueError):
            check_rto_rpo.validate_profile_availability(bad)

    def test_positive_production_drill_passes_with_manifest(self) -> None:
        drill = json.loads(
            (FIXTURES / "pitr-drill-pass-production.json").read_text(encoding="utf-8")
        )
        res = check_rto_rpo.evaluate_drill(
            self.profile, drill, manifest=self.manifest
        )
        self.assertTrue(res["ok"])
        self.assertEqual(res["violations"], [])
        self.assertEqual(res["target_rto_seconds"], 3600)
        self.assertEqual(res["target_rpo_seconds"], 300)

    def test_positive_timestamp_derived_staging_drill_passes(self) -> None:
        drill = json.loads(
            (FIXTURES / "pitr-drill-pass-timestamps.json").read_text(encoding="utf-8")
        )
        res = check_rto_rpo.evaluate_drill(
            self.profile, drill, manifest=self.manifest
        )
        self.assertTrue(res["ok"])
        self.assertEqual(res["measured_rto_seconds"], 270.0)
        self.assertEqual(res["measured_rpo_seconds"], 120.0)

    def test_positive_real_pitr_manifest_builder_integration(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            bdir = Path(tmp) / "backup-042"
            bdir.mkdir()
            (bdir / "base.tar.gz").write_bytes(b"synthetic-pg-basebackup-bytes")
            built = pitr_manifest.build_manifest(bdir, "backup-042", "cut_point_42")
            drill = {
                "tier": "production",
                "backup_id": "backup-042",
                "restore_point": "cut_point_42",
                "restore_verified": True,
                "measured_rto_seconds": 300,
                "measured_rpo_seconds": 60,
            }
            res = check_rto_rpo.evaluate_drill(
                self.profile, drill, manifest=built
            )
            self.assertTrue(res["ok"])

    def test_negative_exceeding_rto_fails(self) -> None:
        drill = json.loads(
            (FIXTURES / "pitr-drill-fail-rto.json").read_text(encoding="utf-8")
        )
        res = check_rto_rpo.evaluate_drill(
            self.profile, drill, manifest=self.manifest
        )
        self.assertFalse(res["ok"])
        self.assertTrue(any("RTO" in v for v in res["violations"]))

    def test_negative_exceeding_rpo_fails(self) -> None:
        drill = json.loads(
            (FIXTURES / "pitr-drill-fail-rpo.json").read_text(encoding="utf-8")
        )
        res = check_rto_rpo.evaluate_drill(
            self.profile, drill, manifest=self.manifest
        )
        self.assertFalse(res["ok"])
        self.assertTrue(any("RPO" in v for v in res["violations"]))

    def test_negative_unverified_restore_fails(self) -> None:
        drill = json.loads(
            (FIXTURES / "pitr-drill-fail-unverified.json").read_text(encoding="utf-8")
        )
        res = check_rto_rpo.evaluate_drill(
            self.profile, drill, manifest=self.manifest
        )
        self.assertFalse(res["ok"])
        self.assertIn("restore_verified is not true", res["violations"])

    def test_negative_manifest_backup_id_mismatch_refused(self) -> None:
        drill = json.loads(
            (FIXTURES / "pitr-drill-pass-production.json").read_text(encoding="utf-8")
        )
        drill["backup_id"] = "backup-999"
        with self.assertRaises(ValueError):
            check_rto_rpo.evaluate_drill(
                self.profile, drill, manifest=self.manifest
            )

    def test_negative_cli_exit_codes(self) -> None:
        rc_pass = check_rto_rpo.main(
            [
                "--profile",
                str(SAMPLE_PROFILE),
                "--drill-result",
                str(FIXTURES / "pitr-drill-pass-production.json"),
                "--pitr-manifest",
                str(FIXTURES / "pitr-manifest-sample.json"),
            ]
        )
        self.assertEqual(rc_pass, 0)

        rc_fail_rto = check_rto_rpo.main(
            [
                "--profile",
                str(SAMPLE_PROFILE),
                "--drill-result",
                str(FIXTURES / "pitr-drill-fail-rto.json"),
            ]
        )
        self.assertEqual(rc_fail_rto, 1)

        rc_fail_rpo = check_rto_rpo.main(
            [
                "--profile",
                str(SAMPLE_PROFILE),
                "--drill-result",
                str(FIXTURES / "pitr-drill-fail-rpo.json"),
            ]
        )
        self.assertEqual(rc_fail_rpo, 1)


if __name__ == "__main__":
    unittest.main()

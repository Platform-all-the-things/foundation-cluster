import copy, datetime, os, subprocess, sys, tempfile, unittest
import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import check_compliance as cc  # noqa: E402

TODAY = datetime.date(2026, 12, 20)
PROFILE = {
    "version": 1, "name": "t",
    "residency": {"enforce": True, "allowed_regions": {"gke": ["asia-southeast1"]}},
    "availability": {"multi_zone_database": True, "rto_minutes": {"production": 60}, "rpo_minutes": {"production": 5}},
    "keys": {"customer_managed": "required", "max_rotation_days": 365},
    "retention": {"audit_days_min": 365, "personal_data_days_max": 730},
}
FACTS = {"global": {"cloud": {"region": "asia-southeast1", "keys": {"customerManaged": True, "rotationDays": 180},
                                "database": {"multiZone": True, "rpoMinutes": 5, "rtoMinutes": 30}},
                   "data": {"retention": {"auditDays": 730, "personalDataDays": 365}}}}


def run(profile=PROFILE, facts=FACTS, tier="production", provider="gke"):
    return cc.check(profile, facts, tier, provider, TODAY)[0]


def mod(path, value):
    f = copy.deepcopy(FACTS)
    d = f
    for k in path[:-1]:
        d = d[k]
    d[path[-1]] = value
    return f


class Checks(unittest.TestCase):
    def test_compliant(self):
        self.assertEqual(run(), [])

    def test_region_outside(self):
        self.assertTrue(any(p.startswith("RESIDENCY") for p in run(facts=mod(["global", "cloud", "region"], "us-east1"))))

    def test_region_missing(self):
        self.assertTrue(any(p.startswith("RESIDENCY") for p in run(facts=mod(["global", "cloud", "region"], ""))))

    def test_single_zone(self):
        self.assertTrue(any(p.startswith("MULTI_ZONE_DB") for p in run(facts=mod(["global", "cloud", "database", "multiZone"], False))))

    def test_rpo_rto_too_high(self):
        self.assertTrue(any(p.startswith("RPO") for p in run(facts=mod(["global", "cloud", "database", "rpoMinutes"], 30))))
        self.assertTrue(any(p.startswith("RTO") for p in run(facts=mod(["global", "cloud", "database", "rtoMinutes"], 120))))

    def test_rpo_missing(self):
        self.assertTrue(any(p.startswith("RPO") for p in run(facts=mod(["global", "cloud", "database", "rpoMinutes"], None))))

    def test_cmk_off_and_rotation(self):
        self.assertTrue(any(p.startswith("KEYS_CMK") for p in run(facts=mod(["global", "cloud", "keys", "customerManaged"], False))))
        self.assertTrue(any(p.startswith("KEY_ROTATION") for p in run(facts=mod(["global", "cloud", "keys", "rotationDays"], 900))))

    def test_retention(self):
        self.assertTrue(any(p.startswith("RETENTION_AUDIT") for p in run(facts=mod(["global", "data", "retention", "auditDays"], 30))))
        self.assertTrue(any(p.startswith("RETENTION_AUDIT") for p in run(facts=mod(["global", "data", "retention", "auditDays"], None))))
        self.assertTrue(any(p.startswith("RETENTION_PERSONAL_DATA") for p in run(facts=mod(["global", "data", "retention", "personalDataDays"], 3650))))
        self.assertTrue(any(p.startswith("RETENTION_PERSONAL_DATA") for p in run(facts=mod(["global", "data", "retention", "personalDataDays"], None))))

    def test_retention_exception_and_invalid_profile(self):
        ok = {"rule": "RETENTION_PERSONAL_DATA", "reason": "legal hold", "approved_by": "dpo", "expires": "2027-03-01"}
        f = mod(["global", "data", "retention", "personalDataDays"], 3650)
        self.assertEqual(run(dict(PROFILE, exceptions=[ok]), f), [])
        with self.assertRaises(SystemExit):
            cc.load_profile_from({"version": 1, "name": "x", "retention": {"audit_days_min": 0}})

    def test_local_exempt(self):
        self.assertEqual(run(facts={"global": {}}, tier="local"), [])

    def test_exception(self):
        f = mod(["global", "cloud", "region"], "us-east1")
        ok = {"rule": "RESIDENCY", "reason": "pilot", "approved_by": "dpo", "expires": "2027-01-31"}
        self.assertEqual(run(dict(PROFILE, exceptions=[ok]), f), [])
        for bad in (dict(ok, expires="2026-12-01"), {k: v for k, v in ok.items() if k != "approved_by"},
                    {k: v for k, v in ok.items() if k != "reason"}, dict(ok, expires="soon"), dict(ok, rule="RPO")):
            self.assertTrue(run(dict(PROFILE, exceptions=[bad]), f), bad)


class Cli(unittest.TestCase):
    def cli(self, profile_text, *extra):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "p.yaml")
            with open(p, "w") as fh:
                fh.write(profile_text)
            return subprocess.run([sys.executable, os.path.join(ROOT, "scripts/check_compliance.py"), "--profile", p,
                                   "--adapters", os.path.join(ROOT, "clients/sample/adapters"), "--provider", "gke",
                                   "--env", "production", *extra], capture_output=True, text=True)

    def test_invalid_profile_exit_2(self):
        for text in ("version: 2\nname: x\n", "version: 1\nname: x\nresidency: {enforce: true}\n",
                     "version: 1\nname: x\nkeys: {customer_managed: maybe}\n"):
            self.assertEqual(self.cli(text).returncode, 2, text)

    def test_missing_profile_exit_2(self):
        r = subprocess.run([sys.executable, os.path.join(ROOT, "scripts/check_compliance.py"), "--profile", "/nonexistent.yaml",
                            "--provider", "gke", "--env", "production"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)

    def test_violation_exit_1(self):
        r = self.cli("version: 1\nname: x\nresidency: {enforce: true, allowed_regions: {gke: [europe-west1]}}\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("VIOLATION RESIDENCY", r.stdout)

    def test_sample_client_passes_everywhere(self):
        prof = os.path.join(ROOT, "clients/sample/compliance-profile.yaml")
        for prov in ("gke", "aks", "eks"):
            for env in ("staging", "production"):
                r = subprocess.run([sys.executable, os.path.join(ROOT, "scripts/check_compliance.py"), "--profile", prof,
                                    "--adapters", os.path.join(ROOT, "clients/sample/adapters"), "--provider", prov, "--env", env],
                                   capture_output=True, text=True)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()

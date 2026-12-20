import copy, json, os, subprocess, sys, tempfile, unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import validate_classification as vc  # noqa: E402

SAMPLE = json.load(open(os.path.join(ROOT, "clients/sample/data-classification.json")))


def mod(fn):
    p = copy.deepcopy(SAMPLE)
    fn(p)
    return vc.check(p)


class Policy(unittest.TestCase):
    def test_sample_policy_is_valid(self):
        self.assertEqual(vc.check(SAMPLE, ["customer", "order", "hold"]), [])

    def test_wrong_schema_version(self):
        self.assertTrue(mod(lambda p: p.update(schema_version=2)))

    def test_levels_need_two_unique(self):
        self.assertTrue(mod(lambda p: p.update(levels=["public"])))
        self.assertTrue(mod(lambda p: p.update(levels=["public", "public", "restricted"])))

    def test_role_with_unknown_level(self):
        self.assertTrue(any("roles.clerk" in e for e in mod(lambda p: p["roles"].update(clerk="secret"))))

    def test_role_names_lowercase(self):
        self.assertTrue(any("lower case" in e for e in mod(lambda p: p["roles"].update(Clerk="internal"))))

    def test_agent_with_unknown_level(self):
        self.assertTrue(any("agents.hold-desk-credit" in e for e in mod(lambda p: p["agents"].update({"hold-desk-credit": "nope"}))))

    def test_empty_roles_or_agents(self):
        self.assertTrue(mod(lambda p: p.update(roles={})))
        self.assertTrue(mod(lambda p: p.update(agents={})))

    def test_unlabelled_or_unknown_field_label(self):
        self.assertTrue(any("customer.creditLimit" in e for e in mod(lambda p: p["resources"]["customer"].update(creditLimit="private"))))
        self.assertTrue(any("customer.creditLimit" in e for e in mod(lambda p: p["resources"]["customer"].update(creditLimit=None))))

    def test_resource_without_fields(self):
        self.assertTrue(mod(lambda p: p["resources"].update(empty={})))

    def test_nested_reference_must_exist(self):
        self.assertTrue(any("hold.notes" in e for e in mod(lambda p: p["resources"]["hold"].update(notes=["missing"]))))

    def test_nested_loop_refused(self):
        self.assertTrue(any("loop" in e for e in mod(lambda p: p["resources"]["note"].update(parent=["hold"]))))

    def test_top_level_must_be_reachable(self):
        self.assertTrue(any("top level" in e for e in mod(lambda p: p["roles"].update(auditor="confidential"))))

    def test_required_resource_missing(self):
        self.assertTrue(any("invoice-x" in e for e in vc.check(SAMPLE, ["invoice-x"])))

    def test_cli_exit_codes(self):
        run = lambda path: subprocess.run([sys.executable, os.path.join(ROOT, "scripts/validate_classification.py"), path], capture_output=True, text=True)
        self.assertEqual(run(os.path.join(ROOT, "clients/sample/data-classification.json")).returncode, 0)
        with tempfile.TemporaryDirectory() as d:
            bad = os.path.join(d, "p.json")
            with open(bad, "w") as fh:
                fh.write("{not json")
            self.assertEqual(run(bad).returncode, 1)
            self.assertEqual(run(os.path.join(d, "missing.json")).returncode, 1)


if __name__ == "__main__":
    unittest.main()

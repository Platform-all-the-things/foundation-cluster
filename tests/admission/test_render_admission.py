import json, os, subprocess, sys, tempfile, unittest
import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCRIPT = os.path.join(ROOT, "scripts", "render_admission.py")


def run(*args, files=None):
    with tempfile.TemporaryDirectory() as d:
        argv = [sys.executable, SCRIPT, *args]
        for name, content in (files or {}).items():
            path = os.path.join(d, name)
            open(path, "w").write(content if isinstance(content, str) else json.dumps(content))
            argv = [a.replace("{" + name + "}", path) for a in argv]
        return subprocess.run(argv, cwd=ROOT, capture_output=True, text=True)


GOOD_SIGNING = {"mode": "keyless", "keyless": {"issuer": "https://token.actions.githubusercontent.com",
                "subject_regexp": "^https://github\\.com/acme/[a-z-]+/\\.github/workflows/publish-image\\.yml@refs/tags/v.+$"},
                "governed_registry": "ghcr.io/acme", "attestation_types": ["https://cyclonedx.org/bom"]}
REGS = {"allowed_registries": ["ghcr.io", "docker.io"]}


class RenderAdmission(unittest.TestCase):
    def test_gatekeeper_uses_the_client_registries(self):
        r = run("gatekeeper", "--registries", "{r.json}", files={"r.json": {"allowed_registries": ["registry.acme.example"]}})
        self.assertEqual(r.returncode, 0, r.stderr)
        d = yaml.safe_load(r.stdout)
        self.assertEqual(d["spec"]["parameters"]["registries"], ["registry.acme.example"])
        self.assertNotIn("ghcr.io", r.stdout)

    def test_repo_defaults_render_both_policies(self):
        self.assertEqual(run("gatekeeper").returncode, 0)
        r = run("kyverno")
        self.assertEqual(r.returncode, 0, r.stderr)
        v = yaml.safe_load(r.stdout)["spec"]["rules"][0]["verifyImages"]
        k = v[0]["attestors"][0]["entries"][0]["keyless"]
        self.assertTrue(k["subjectRegExp"].startswith("^"))
        self.assertEqual(len(v[1]["attestations"]), 2)

    def test_client_identity_reaches_the_policy(self):
        r = run("kyverno", "--registries", "{r.json}", "--signing", "{s.json}", files={"r.json": REGS, "s.json": GOOD_SIGNING})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("acme", r.stdout)
        self.assertNotIn("Platform-all-the-things", r.stdout)
        self.assertIn('"ghcr.io/acme/*"', r.stdout)

    def refused(self, signing=None, regs=REGS, why=""):
        r = run("kyverno", "--registries", "{r.json}", "--signing", "{s.json}", files={"r.json": regs, "s.json": signing})
        self.assertEqual(r.returncode, 2, f"{why} was rendered:\n{r.stdout}")
        self.assertEqual(r.stdout, "")
        return r.stderr

    def test_refusals(self):
        def with_(**kw):
            d = json.loads(json.dumps(GOOD_SIGNING)); d.update(kw); return d
        def keyless(**kw):
            d = json.loads(json.dumps(GOOD_SIGNING)); d["keyless"].update(kw); return d
        self.assertIn("subject_regexp", self.refused(keyless(subject_regexp=""), why="empty identity"))
        for loose in (".*", "^.*$", "https://github.com/acme/x", "^https://github.com/acme/.*"):
            self.refused(keyless(subject_regexp=loose), why=f"unanchored or open identity {loose}")
        self.refused(keyless(subject_regexp="^(unclosed$"), why="invalid regexp")
        self.assertIn("issuer", self.refused(keyless(issuer="token.example"), why="issuer without https"))
        self.refused(with_(mode="shared-secret"), why="unknown mode")
        self.refused(with_(governed_registry="*"), why="wildcard registry")
        self.refused(with_(governed_registry="evil.example.com/acme"), why="governed registry outside the allowlist")
        self.refused(with_(attestation_types=["cyclonedx"]), why="attestation type that is not a URI")
        self.refused(GOOD_SIGNING, regs={"allowed_registries": []}, why="empty allowlist")
        self.refused(GOOD_SIGNING, regs={"allowed_registries": ["*"]}, why="wildcard allowlist")
        self.refused(GOOD_SIGNING, regs={}, why="missing allowlist")

    def test_missing_files_are_named(self):
        r = run("kyverno", "--signing", "/nonexistent/signing.json")
        self.assertEqual(r.returncode, 2)
        self.assertIn("supplied by the client config", r.stderr)
        r = run("gatekeeper", "--registries", "/nonexistent/r.json")
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()

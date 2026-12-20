import copy
import os
import shutil
import sys
import tempfile
import unittest

import yaml

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(REPO_ROOT, "scripts"))

import bom_skew_check as checker  # noqa: E402


def _copy_fixture_repo(dst):
    """Copy minimal repo files inspected by bom_skew_check into a temp directory."""
    shutil.copy2(os.path.join(REPO_ROOT, "platform-bom.yaml"), os.path.join(dst, "platform-bom.yaml"))
    shutil.copytree(
        os.path.join(REPO_ROOT, "releases", "agent-layer"),
        os.path.join(dst, "releases", "agent-layer"),
    )
    shutil.copytree(os.path.join(REPO_ROOT, "charts"), os.path.join(dst, "charts"))
    os.makedirs(os.path.join(dst, ".github", "workflows"), exist_ok=True)
    shutil.copy2(
        os.path.join(REPO_ROOT, ".github", "workflows", "ci.yml"),
        os.path.join(dst, ".github", "workflows", "ci.yml"),
    )


class PlatformBomSkewTest(unittest.TestCase):
    def test_committed_bom_matches_repo_without_skew(self):
        problems = checker.validate_repo(REPO_ROOT)
        self.assertEqual(problems, [], f"unexpected BOM skew: {problems}")

    def test_negative_release_set_version_skew_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            _copy_fixture_repo(tmp)
            rset_path = os.path.join(tmp, "releases", "agent-layer", "release-set.yaml")
            with open(rset_path, encoding="utf-8") as fh:
                rset = yaml.safe_load(fh)
            for step in rset["steps"]:
                if step.get("name") == "agentregistry":
                    step["version"] = "0.5.1"
            with open(rset_path, "w", encoding="utf-8") as fh:
                yaml.safe_dump(rset, fh)

            problems = checker.validate_repo(tmp)
            self.assertTrue(
                any("agentLayer.agentregistry version skew" in p for p in problems),
                f"expected agentregistry version skew error, got: {problems}",
            )

    def test_negative_paired_crd_controller_skew_fails(self):
        with open(os.path.join(REPO_ROOT, "platform-bom.yaml"), encoding="utf-8") as fh:
            bom = yaml.safe_load(fh)
        mutated = copy.deepcopy(bom)
        mutated["agentLayer"]["kagent-crds"]["version"] = "1.0.9"
        problems = checker.check_paired_components(mutated)
        self.assertTrue(
            any("kagent-crds" in p and "kagent" in p for p in problems),
            f"expected paired component skew error, got: {problems}",
        )

    def test_negative_chart_image_digest_skew_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            _copy_fixture_repo(tmp)
            vals_path = os.path.join(tmp, "charts", "shared-postgres", "values.yaml")
            with open(vals_path, encoding="utf-8") as fh:
                vals = yaml.safe_load(fh)
            vals["image"]["digest"] = "sha256:" + ("0" * 64)
            with open(vals_path, "w", encoding="utf-8") as fh:
                yaml.safe_dump(vals, fh)

            problems = checker.validate_repo(tmp)
            self.assertTrue(
                any("charts.shared-postgres.image.digest skew" in p for p in problems),
                f"expected chart image digest skew error, got: {problems}",
            )

    def test_negative_kubernetes_tier_minor_skew_fails(self):
        with open(os.path.join(REPO_ROOT, "platform-bom.yaml"), encoding="utf-8") as fh:
            bom = yaml.safe_load(fh)
        mutated = copy.deepcopy(bom)
        mutated["kubernetes"]["tiers"]["staging"]["k8s"] = "1.36"
        mutated["kubernetes"]["tiers"]["production"]["k8s"] = "1.34"
        problems = checker.check_kubernetes_skew(mutated)
        self.assertTrue(
            any("maxTierMinorSkew" in p for p in problems),
            f"expected kubernetes tier minor skew error, got: {problems}",
        )

    def test_negative_ci_helm_version_skew_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            _copy_fixture_repo(tmp)
            ci_path = os.path.join(tmp, ".github", "workflows", "ci.yml")
            with open(ci_path, encoding="utf-8") as fh:
                text = fh.read()
            text = text.replace("v4.3.3", "v4.2.0", 1)
            with open(ci_path, "w", encoding="utf-8") as fh:
                fh.write(text)

            problems = checker.validate_repo(tmp)
            self.assertTrue(
                any("CI helm version skew" in p for p in problems),
                f"expected CI helm version skew error, got: {problems}",
            )


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Render-guard unit tests for charts/agent-gateway-policy (capability row 55).

Verifies:
- Positive renders succeed across adapters/environments (with gateway enabled and disabled)
  and emit AgentgatewayPolicy local rateLimit rules + Envoy outlier_detection.
- Negative guards refuse policies without a quota, with quota disabled, with an unlimited
  or zero/negative quota, without a rate limit, without an identity key, with unpinned or
  :latest images, or with sandbox profile in staging.
"""
import os
import shutil
import subprocess
import unittest

import yaml

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
CHART_DIR = os.path.join(REPO_ROOT, "charts", "agent-gateway-policy")
HELM_BIN = os.environ.get("HELM_BIN") or shutil.which("helm") or "helm"


def run_helm_template(*extra_args):
    cmd = [
        HELM_BIN,
        "template",
        "agp-test",
        CHART_DIR,
        *extra_args,
    ]
    return subprocess.run(cmd, capture_output=True, text=True, check=False)


class AgentGatewayPolicyRenderGuardsTest(unittest.TestCase):
    def test_positive_render_local_with_gateway_enabled(self):
        res = run_helm_template(
            "-f", os.path.join(REPO_ROOT, "adapters", "local", "values.yaml"),
            "-f", os.path.join(CHART_DIR, "values-local.yaml"),
            "--set", "gateway.enabled=true",
        )
        self.assertEqual(res.returncode, 0, f"expected render success, stderr: {res.stderr}")
        docs = [d for d in yaml.safe_load_all(res.stdout) if isinstance(d, dict)]
        kinds = [d.get("kind") for d in docs]
        self.assertIn("Gateway", kinds)
        self.assertIn("HTTPRoute", kinds)
        self.assertIn("AgentgatewayPolicy", kinds)

        rate_policies = [
            d for d in docs
            if d.get("kind") == "AgentgatewayPolicy"
            and ((d.get("spec") or {}).get("traffic") or {}).get("rateLimit")
        ]
        self.assertEqual(len(rate_policies), 1)
        local_rules = rate_policies[0]["spec"]["traffic"]["rateLimit"]["local"]
        self.assertEqual(len(local_rules), 2)
        self.assertEqual(local_rules[0]["key"], "request.headers['x-agent-id']")
        self.assertEqual(local_rules[1]["key"], "request.headers['x-agent-id']")
        self.assertGreaterEqual(local_rules[1]["requests"], 1)

        envoy_cms = [
            d for d in docs
            if d.get("kind") == "ConfigMap"
            and (d.get("metadata") or {}).get("name", "").endswith("-envoy-config")
        ]
        self.assertEqual(len(envoy_cms), 1)
        envoy_cfg = yaml.safe_load(envoy_cms[0]["data"]["envoy.yaml"])
        cluster = envoy_cfg["static_resources"]["clusters"][0]
        self.assertEqual(cluster["common_lb_config"]["healthy_panic_threshold"]["value"], 0)
        self.assertEqual(cluster["outlier_detection"]["max_ejection_percent"], 100)
        self.assertGreaterEqual(cluster["outlier_detection"]["consecutive_5xx"], 1)

    def test_positive_render_all_environments(self):
        for provider in ("local", "gke", "aks", "eks"):
            for env in ("local", "staging", "production"):
                res = run_helm_template(
                    "-f", os.path.join(REPO_ROOT, "adapters", provider, "values.yaml"),
                    "-f", os.path.join(CHART_DIR, f"values-{env}.yaml"),
                )
                self.assertEqual(
                    res.returncode,
                    0,
                    f"failed for {provider}/{env}: {res.stderr}",
                )

    def _assert_refused(self, why, *extra_args):
        res = run_helm_template(
            "-f", os.path.join(REPO_ROOT, "adapters", "local", "values.yaml"),
            "-f", os.path.join(CHART_DIR, "values-local.yaml"),
            *extra_args,
        )
        self.assertNotEqual(
            res.returncode,
            0,
            f"expected render guard refusal for: {why}, but template succeeded",
        )

    def test_refuses_missing_quota(self):
        self._assert_refused("policy.quota=null", "--set", "policy.quota=null")

    def test_refuses_disabled_quota(self):
        self._assert_refused("policy.quota.enabled=false", "--set", "policy.quota.enabled=false")

    def test_refuses_unlimited_flag(self):
        self._assert_refused("policy.quota.unlimited=true", "--set", "policy.quota.unlimited=true")

    def test_refuses_unlimited_string_quota(self):
        self._assert_refused("policy.quota.requests=unlimited", "--set-string", "policy.quota.requests=unlimited")

    def test_refuses_zero_quota(self):
        self._assert_refused("policy.quota.requests=0", "--set", "policy.quota.requests=0")

    def test_refuses_negative_quota(self):
        self._assert_refused("policy.quota.requests=-1", "--set", "policy.quota.requests=-1")

    def test_refuses_null_quota_requests(self):
        self._assert_refused("policy.quota.requests=null", "--set", "policy.quota.requests=null")

    def test_refuses_zero_rate_limit(self):
        self._assert_refused("policy.rateLimit.requests=0", "--set", "policy.rateLimit.requests=0")

    def test_refuses_empty_identity_key(self):
        self._assert_refused("empty policy.identityKey", "--set", "policy.identityKey=")

    def test_refuses_zero_circuit_breaker_threshold(self):
        self._assert_refused(
            "policy.circuitBreaker.consecutiveFailures=0",
            "--set",
            "policy.circuitBreaker.consecutiveFailures=0",
        )

    def test_refuses_latest_and_unpinned_images(self):
        self._assert_refused("backend latest tag", "--set", "image.tag=latest")
        self._assert_refused("backend empty digest", "--set", "image.digest=")
        self._assert_refused("envoy latest tag", "--set", "envoyImage.tag=latest")
        self._assert_refused("envoy empty digest", "--set", "envoyImage.digest=")

    def test_refuses_sandbox_in_staging(self):
        res = run_helm_template(
            "-f", os.path.join(REPO_ROOT, "adapters", "gke", "values.yaml"),
            "-f", os.path.join(CHART_DIR, "values-staging.yaml"),
            "--set", "global.org.profile=sandbox",
        )
        self.assertNotEqual(res.returncode, 0, "sandbox profile in staging must be refused")


if __name__ == "__main__":
    unittest.main(verbosity=2)

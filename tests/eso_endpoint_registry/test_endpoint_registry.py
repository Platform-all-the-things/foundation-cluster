import copy
import os
import sys
import unittest

import yaml

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import check_endpoint_registry as checker  # noqa: E402

REGISTRY_PATH = os.path.join(ROOT, "config", "endpoint-registry.yaml")
CHART_VALUES_PATH = os.path.join(ROOT, "charts", "eso-endpoint-registry", "values.yaml")


def _load_registry():
    with open(REGISTRY_PATH, encoding="utf-8") as fh:
        return yaml.safe_load(fh)


class EndpointRegistryTests(unittest.TestCase):
    def test_shipped_registry_valid_for_all_environments(self):
        reg = _load_registry()
        self.assertEqual(checker.validate_registry(reg), [])

    def test_shipped_chart_values_match_canonical_registry(self):
        reg = _load_registry()
        with open(CHART_VALUES_PATH, encoding="utf-8") as fh:
            vals = yaml.safe_load(fh)
        self.assertEqual(checker.validate_chart_values(reg, vals, env_name="local"), [])

    def test_unknown_endpoint_is_refused(self):
        reg = _load_registry()
        endpoints = reg["environments"]["local"]["endpoints"]
        problems = checker.resolve_endpoint(endpoints, "rogue-service", "http://rogue.invalid:9999")
        self.assertTrue(any("unknown endpoint" in p for p in problems))

    def test_mismatched_mcp_url_is_refused(self):
        reg = _load_registry()
        endpoints = reg["environments"]["local"]["endpoints"]
        problems = checker.resolve_endpoint(
            endpoints, "hold-desk-mcp", "http://spoofed-mcp.invalid:3002"
        )
        self.assertTrue(any("mismatch" in p for p in problems))

    def test_consumer_calling_unknown_endpoint_is_refused(self):
        reg = copy.deepcopy(_load_registry())
        reg["environments"]["local"]["consumers"]["backend"]["calls"]["ghost-api"] = (
            "http://ghost-api.invalid:8080"
        )
        problems = checker.validate_registry(reg, env_filter="local")
        self.assertTrue(any("unknown endpoint 'ghost-api'" in p for p in problems))

    def test_plain_http_in_production_is_refused(self):
        reg = copy.deepcopy(_load_registry())
        reg["environments"]["production"]["endpoints"]["hold-desk-backend"]["url"] = (
            "http://hold-desk-api.prod.internal.invalid"
        )
        problems = checker.validate_registry(reg, env_filter="production")
        self.assertTrue(any("requires https" in p for p in problems))

    def test_missing_mcp_consumer_is_refused(self):
        reg = copy.deepcopy(_load_registry())
        del reg["environments"]["local"]["consumers"]["mcp"]
        problems = checker.validate_registry(reg, env_filter="local")
        self.assertTrue(any("missing required consumer 'mcp'" in p for p in problems))


if __name__ == "__main__":
    unittest.main()

"""Unit tests for scripts/async_workflow_submit.py (A2 minimal viable slice)."""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import async_workflow_submit as awf  # noqa: E402


class InMemoryBackend:
    def __init__(self) -> None:
        self.cms: dict[tuple[str, str], dict[str, Any]] = {}
        self.jobs: dict[tuple[str, str], dict[str, Any]] = {}
        self.statuses: dict[tuple[str, str], dict[str, Any]] = {}
        self.create_calls: list[str] = []

    def get_json_map(self, namespace: str, cm_name: str) -> dict[str, Any]:
        return copy.deepcopy(self.cms.get((namespace, cm_name), {}))

    def put_json_map(self, namespace: str, cm_name: str, data: dict[str, Any]) -> None:
        self.cms[(namespace, cm_name)] = copy.deepcopy(data)

    def job_exists(self, namespace: str, name: str) -> bool:
        return (namespace, name) in self.jobs

    def create_job(self, manifest: dict[str, Any]) -> None:
        ns = manifest["metadata"]["namespace"]
        name = manifest["metadata"]["name"]
        self.jobs[(ns, name)] = copy.deepcopy(manifest)
        self.create_calls.append(name)

    def get_job_status(self, namespace: str, name: str) -> dict[str, Any]:
        return copy.deepcopy(self.statuses.get((namespace, name), {}))


class TestAsyncWorkflow(unittest.TestCase):
    def test_duplicate_idempotency_key_does_not_execute_twice(self) -> None:
        backend = InMemoryBackend()
        first = awf.submit_request(
            backend,
            namespace="async-workflow-ci",
            idempotency_key="idem-alpha-001",
            payload='{"hold_id":"H-100"}',
        )
        second = awf.submit_request(
            backend,
            namespace="async-workflow-ci",
            idempotency_key="idem-alpha-001",
            payload='{"hold_id":"H-100"}',
        )
        self.assertEqual(first["status"], "submitted")
        self.assertEqual(second["status"], "duplicate_skipped")
        self.assertEqual(len(backend.create_calls), 1)

    def test_poisoned_request_lands_in_dlq_after_retry_limit(self) -> None:
        backend = InMemoryBackend()
        raw_payload = '{"hold_id":"H-POISON-999","note":"do-not-store-raw"}'
        res = awf.submit_request(
            backend,
            namespace="async-workflow-ci",
            idempotency_key="idem-poison-999",
            payload=raw_payload,
            poison=True,
            backoff_limit=2,
        )
        name = res["job_name"]
        backend.statuses[("async-workflow-ci", name)] = {
            "failed": 3,
            "conditions": [{"type": "Failed", "status": "True", "reason": "BackoffLimitExceeded"}],
        }

        rec = awf.reconcile(backend, namespace="async-workflow-ci")
        self.assertEqual(rec["dead_lettered"], ["idem-poison-999"])
        self.assertEqual(rec["dlq_count"], 1)

        dlq = backend.get_json_map("async-workflow-ci", awf.DLQ_CM)
        entry = dlq["idem-poison-999"]
        self.assertEqual(entry["reason"], "BackoffLimitExceeded")
        self.assertEqual(entry["attempts"], 3)
        self.assertEqual(entry["payload_sha256"], awf.payload_digest(raw_payload))
        self.assertNotIn("do-not-store-raw", str(dlq))

    def test_empty_idempotency_key_rejected(self) -> None:
        backend = InMemoryBackend()
        with self.assertRaises(ValueError):
            awf.submit_request(
                backend,
                namespace="async-workflow-ci",
                idempotency_key="   ",
                payload="{}",
            )


if __name__ == "__main__":
    unittest.main()

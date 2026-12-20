#!/usr/bin/env python3
"""Minimal viable A2 async workflow runner backed by Kubernetes Jobs.

Controls:
  - Idempotency key deduplication (deterministic Job name + ledger ConfigMap)
  - Bounded retry with Kubernetes Job exponential backoff (backoffLimit)
  - Dead-letter record (DLQ ConfigMap) storing payload SHA-256 only (no raw payload)
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import subprocess
import sys
from typing import Any, Protocol

PINNED_PYTHON_IMAGE = (
    "docker.io/library/python:3.15.3-slim"
    "@sha256:614f36057c9e5cc2d5e0f537d9e6986170e27bc010d05aefe969ab3e11da9f5f"
)
LEDGER_CM = "async-workflow-ledger"
DLQ_CM = "async-workflow-dlq"


def _utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat().replace("+00:00", "Z")


def job_name_for_key(idempotency_key: str) -> str:
    digest = hashlib.sha256(idempotency_key.encode("utf-8")).hexdigest()[:16]
    return f"awf-{digest}"


def payload_digest(payload: str) -> str:
    return "sha256:" + hashlib.sha256(payload.encode("utf-8")).hexdigest()


def build_job_manifest(
    *,
    namespace: str,
    idempotency_key: str,
    payload: str,
    poison: bool = False,
    backoff_limit: int = 2,
) -> dict[str, Any]:
    name = job_name_for_key(idempotency_key)
    digest = payload_digest(payload)
    worker_code = (
        "import json, os, sys; "
        "poison = os.environ.get('AWF_POISON') == 'true'; "
        "print(json.dumps({'event':'attempt','job':os.environ['AWF_JOB'],'payload_sha256':os.environ['AWF_PAYLOAD_SHA256'],'poison':poison}), flush=True); "
        "sys.exit(1 if poison else 0)"
    )
    return {
        "apiVersion": "batch/v1",
        "kind": "Job",
        "metadata": {
            "name": name,
            "namespace": namespace,
            "labels": {
                "app.kubernetes.io/name": "async-workflow-worker",
                "platform.all-the-things/idempotency-hash": name[4:],
            },
        },
        "spec": {
            "backoffLimit": backoff_limit,
            "activeDeadlineSeconds": 120,
            "template": {
                "metadata": {
                    "labels": {
                        "app.kubernetes.io/name": "async-workflow-worker",
                    }
                },
                "spec": {
                    "restartPolicy": "Never",
                    "automountServiceAccountToken": False,
                    "securityContext": {
                        "runAsNonRoot": True,
                        "runAsUser": 65534,
                        "runAsGroup": 65534,
                        "fsGroup": 65534,
                        "seccompProfile": {"type": "RuntimeDefault"},
                    },
                    "containers": [
                        {
                            "name": "worker",
                            "image": PINNED_PYTHON_IMAGE,
                            "imagePullPolicy": "IfNotPresent",
                            "command": ["python3", "-c", worker_code],
                            "env": [
                                {"name": "AWF_JOB", "value": name},
                                {"name": "AWF_PAYLOAD_SHA256", "value": digest},
                                {"name": "AWF_POISON", "value": "true" if poison else "false"},
                            ],
                            "securityContext": {
                                "allowPrivilegeEscalation": False,
                                "readOnlyRootFilesystem": True,
                                "runAsNonRoot": True,
                                "capabilities": {"drop": ["ALL"]},
                            },
                            "resources": {
                                "requests": {"cpu": "10m", "memory": "32Mi"},
                                "limits": {"cpu": "100m", "memory": "64Mi"},
                            },
                        }
                    ],
                },
            },
        },
    }


class Backend(Protocol):
    def get_json_map(self, namespace: str, cm_name: str) -> dict[str, Any]: ...
    def put_json_map(self, namespace: str, cm_name: str, data: dict[str, Any]) -> None: ...
    def job_exists(self, namespace: str, name: str) -> bool: ...
    def create_job(self, manifest: dict[str, Any]) -> None: ...
    def get_job_status(self, namespace: str, name: str) -> dict[str, Any]: ...


class KubectlBackend:
    def _run(self, args: list[str], *, input_text: str | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["kubectl", *args],
            input=input_text,
            capture_output=True,
            text=True,
            check=check,
        )

    def get_json_map(self, namespace: str, cm_name: str) -> dict[str, Any]:
        proc = self._run(
            ["-n", namespace, "get", "configmap", cm_name, "-o", "jsonpath={.data.records\\.json}"],
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout.strip():
            return {}
        return json.loads(proc.stdout)

    def put_json_map(self, namespace: str, cm_name: str, data: dict[str, Any]) -> None:
        manifest = {
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {"name": cm_name, "namespace": namespace},
            "data": {"records.json": json.dumps(data, indent=2, sort_keys=True)},
        }
        self._run(["apply", "-f", "-"], input_text=json.dumps(manifest))

    def job_exists(self, namespace: str, name: str) -> bool:
        proc = self._run(["-n", namespace, "get", "job", name], check=False)
        return proc.returncode == 0

    def create_job(self, manifest: dict[str, Any]) -> None:
        self._run(["apply", "-f", "-"], input_text=json.dumps(manifest))

    def get_job_status(self, namespace: str, name: str) -> dict[str, Any]:
        proc = self._run(["-n", namespace, "get", "job", name, "-o", "jsonpath={.status}"], check=False)
        if proc.returncode != 0 or not proc.stdout.strip():
            return {}
        return json.loads(proc.stdout)


def submit_request(
    backend: Backend,
    *,
    namespace: str,
    idempotency_key: str,
    payload: str,
    poison: bool = False,
    backoff_limit: int = 2,
) -> dict[str, Any]:
    if not idempotency_key.strip():
        raise ValueError("idempotency_key must not be empty")

    name = job_name_for_key(idempotency_key)
    ledger = backend.get_json_map(namespace, LEDGER_CM)

    if idempotency_key in ledger or backend.job_exists(namespace, name):
        existing = ledger.get(idempotency_key, {"job_name": name, "state": "existing"})
        return {
            "status": "duplicate_skipped",
            "idempotency_key": idempotency_key,
            "job_name": existing.get("job_name", name),
            "existing_state": existing.get("state", "unknown"),
        }

    manifest = build_job_manifest(
        namespace=namespace,
        idempotency_key=idempotency_key,
        payload=payload,
        poison=poison,
        backoff_limit=backoff_limit,
    )
    backend.create_job(manifest)

    ledger[idempotency_key] = {
        "job_name": name,
        "payload_sha256": payload_digest(payload),
        "backoff_limit": backoff_limit,
        "state": "submitted",
        "submitted_at": _utc_now(),
    }
    backend.put_json_map(namespace, LEDGER_CM, ledger)

    return {
        "status": "submitted",
        "idempotency_key": idempotency_key,
        "job_name": name,
        "payload_sha256": payload_digest(payload),
    }


def reconcile(backend: Backend, *, namespace: str) -> dict[str, Any]:
    ledger = backend.get_json_map(namespace, LEDGER_CM)
    dlq = backend.get_json_map(namespace, DLQ_CM)
    updated_count = 0
    dead_lettered: list[str] = []

    for key, entry in ledger.items():
        if entry.get("state") in {"succeeded", "dead_lettered"}:
            continue
        status = backend.get_job_status(namespace, entry["job_name"])
        conditions = status.get("conditions") or []
        succeeded = int(status.get("succeeded") or 0)
        failed = int(status.get("failed") or 0)

        if succeeded >= 1:
            entry["state"] = "succeeded"
            entry["attempts"] = succeeded + failed
            entry["completed_at"] = _utc_now()
            updated_count += 1
            continue

        failed_cond = next(
            (c for c in conditions if c.get("type") == "Failed" and c.get("status") == "True"),
            None,
        )
        if failed_cond is not None:
            reason = str(failed_cond.get("reason") or "BackoffLimitExceeded")
            attempts = max(failed, int(entry.get("backoff_limit", 2)) + 1)
            entry["state"] = "dead_lettered"
            entry["attempts"] = attempts
            entry["dead_lettered_at"] = _utc_now()
            dlq[key] = {
                "idempotency_key": key,
                "job_name": entry["job_name"],
                "payload_sha256": entry["payload_sha256"],
                "reason": reason,
                "attempts": attempts,
                "dead_lettered_at": entry["dead_lettered_at"],
            }
            dead_lettered.append(key)
            updated_count += 1

    if updated_count > 0:
        backend.put_json_map(namespace, LEDGER_CM, ledger)
    if dead_lettered:
        backend.put_json_map(namespace, DLQ_CM, dlq)

    return {
        "updated": updated_count,
        "dead_lettered": dead_lettered,
        "dlq_count": len(dlq),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="A2 async workflow Job submitter and DLQ reconciler")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_sub = sub.add_parser("submit", help="Submit an idempotent async workflow Job")
    p_sub.add_argument("--namespace", required=True)
    p_sub.add_argument("--idempotency-key", required=True)
    p_sub.add_argument("--payload", required=True)
    p_sub.add_argument("--poison", action="store_true")
    p_sub.add_argument("--backoff-limit", type=int, default=2)

    p_rec = sub.add_parser("reconcile", help="Reconcile completed/failed Jobs into ledger and DLQ")
    p_rec.add_argument("--namespace", required=True)

    args = parser.parse_args(argv)
    backend = KubectlBackend()

    if args.cmd == "submit":
        result = submit_request(
            backend,
            namespace=args.namespace,
            idempotency_key=args.idempotency_key,
            payload=args.payload,
            poison=args.poison,
            backoff_limit=args.backoff_limit,
        )
    else:
        result = reconcile(backend, namespace=args.namespace)

    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

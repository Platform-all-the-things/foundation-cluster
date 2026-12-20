# A2 Async Workflow Layer — Minimal Viable Slice

## Purpose
Provide a minimal, zero-broker, kind-tested reference for asynchronous agent/platform work items using native Kubernetes `batch/v1` Jobs before introducing any managed queue or workflow engine.

## Architecture
- **Idempotency key & deterministic Job identity**: Every request carries an `idempotency_key`. The submitter hashes it (`sha256(key)[:16]`) to form a deterministic Job name (`awf-<hash>`) and records state in the `async-workflow-ledger` ConfigMap.
  - A duplicate submission with the same `idempotency_key` detects the existing ledger entry or Job and returns `duplicate_skipped` without executing a second time.
- **Bounded retry with backoff**: Work executes inside a hardened Kubernetes `Job` with `backoffLimit` (default `2`, meaning up to 3 total attempts) and native Kubernetes exponential backoff (`10s -> 20s -> ...`), `restartPolicy: Never`, and `activeDeadlineSeconds`.
- **Dead-letter record**: A reconciler inspects Jobs whose `Failed` condition is `True` (retry limit exhausted) and writes a structured entry into the `async-workflow-dlq` ConfigMap containing `idempotency_key`, `job_name`, `reason`, `attempts`, `payload_sha256`, and `dead_lettered_at`.
- **Hash-only audit posture (D-2)**: Ledger and dead-letter records store `payload_sha256` rather than raw request payloads.

## Security & Pod Defaults
- Pinned multi-arch Python image digest (`python:3.15.3-slim@sha256:...`).
- `runAsNonRoot: true`, `runAsUser: 65534`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities: drop: [ALL]`, `seccompProfile: RuntimeDefault`.
- `automountServiceAccountToken: false`.

## Failure Modes & Negative Tests
1. **Duplicate delivery**: Resubmitting an already-seen `idempotency_key` must return `duplicate_skipped` and never spawn a second Job or increment execution count.
2. **Poisoned payload**: A request that always fails must be retried by Kubernetes up to `backoffLimit` and then land in `async-workflow-dlq` with `state: dead_lettered`.

## Path Beyond MVS
When throughput, cross-cluster durability, or long-running human-in-the-loop waits exceed Kubernetes Job/ConfigMap limits, swap the store/runner behind the same `idempotency_key` + `payload_sha256` + DLQ contract for Postgres-backed workers or a dedicated workflow engine.

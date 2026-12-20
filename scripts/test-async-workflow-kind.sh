#!/usr/bin/env bash
# End-to-end verification of A2 async workflow layer (minimal viable slice) on kind:
#   1. Unit tests for scripts/async_workflow_submit.py
#   2. Create restricted namespace async-workflow-ci
#   3. Submit a normal request -> Job succeeds once
#   4. Submit a duplicate request with the same idempotency key -> skipped, only 1 Job exists
#   5. Submit a poisoned request (backoffLimit=1 for fast CI) -> retries, fails, reconciles into DLQ ConfigMap
set -euo pipefail
cd "$(dirname "$0")/.."

NS="async-workflow-ci"

echo "==> Step 0: Run A2 async workflow unit tests"
python3 -m unittest discover -s tests/async_workflow -v

echo "==> Step 1: Create restricted namespace ${NS}"
kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

echo "==> Step 2: Submit normal request and wait for Job completion"
RES1="$(python3 scripts/async_workflow_submit.py submit \
  --namespace "$NS" \
  --idempotency-key "idem-alpha-001" \
  --payload '{"hold_id":"H-100"}' \
  --backoff-limit 2)"
echo "$RES1"
JOB1="$(echo "$RES1" | python3 -c 'import json,sys; print(json.load(sys.stdin)["job_name"])')"
kubectl -n "$NS" wait --for=condition=complete "job/${JOB1}" --timeout=120s >/dev/null

REC1="$(python3 scripts/async_workflow_submit.py reconcile --namespace "$NS")"
echo "ok   normal job succeeded: ${REC1}"

echo "==> Step 3 (negative): Submit duplicate request with same idempotency key"
RES_DUP="$(python3 scripts/async_workflow_submit.py submit \
  --namespace "$NS" \
  --idempotency-key "idem-alpha-001" \
  --payload '{"hold_id":"H-100"}' \
  --backoff-limit 2)"
echo "$RES_DUP"
DUP_STATUS="$(echo "$RES_DUP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["status"])')"
test "$DUP_STATUS" = "duplicate_skipped" || { echo "FAIL: expected duplicate_skipped, got $DUP_STATUS"; exit 1; }

JOB_COUNT="$(kubectl -n "$NS" get jobs -l "platform.all-the-things/idempotency-hash=${JOB1#awf-}" --no-headers | wc -l | tr -d ' ')"
test "$JOB_COUNT" = "1" || { echo "FAIL: expected exactly 1 Job for idem-alpha-001, got $JOB_COUNT"; exit 1; }
echo "ok   duplicate request skipped; Job count remains 1"

echo "==> Step 4 (negative): Submit poisoned request and assert dead-letter after retry limit"
RES_POISON="$(python3 scripts/async_workflow_submit.py submit \
  --namespace "$NS" \
  --idempotency-key "idem-poison-999" \
  --payload '{"hold_id":"H-POISON-999","note":"sensitive-sentinel"}' \
  --poison \
  --backoff-limit 1)"
echo "$RES_POISON"
JOB_POISON="$(echo "$RES_POISON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["job_name"])')"
kubectl -n "$NS" wait --for=condition=failed "job/${JOB_POISON}" --timeout=180s >/dev/null

REC_POISON="$(python3 scripts/async_workflow_submit.py reconcile --namespace "$NS")"
echo "$REC_POISON"

DLQ_JSON="$(kubectl -n "$NS" get configmap async-workflow-dlq -o jsonpath='{.data.records\.json}')"
echo "$DLQ_JSON" | python3 -c '
import json, sys
dlq = json.load(sys.stdin)
assert "idem-poison-999" in dlq, f"missing poisoned key in DLQ: {dlq}"
entry = dlq["idem-poison-999"]
assert entry["attempts"] >= 2, f"expected >=2 retry attempts, got {entry}"
assert entry["payload_sha256"].startswith("sha256:"), entry
assert "sensitive-sentinel" not in json.dumps(dlq), "raw payload leaked into DLQ!"
print("ok   poisoned request dead-lettered with hash-only audit record")
'

echo "async-workflow-kind: ok"

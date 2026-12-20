#!/usr/bin/env bash
# End-to-end verification of Backstage catalog and scaffolder on a kind cluster
# under PodSecurity restricted enforcement.
set -euo pipefail
cd "$(dirname "$0")/.."

NAMESPACE="${BACKSTAGE_NAMESPACE:-foundation-portal}"
LOCAL_PORT="${BACKSTAGE_LOCAL_PORT:-17007}"
PF_PID=""

cleanup() {
  if [ -n "$PF_PID" ]; then
    kill "$PF_PID" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

echo "==> Step 1: Install cloud-adapter and create restricted namespace $NAMESPACE"
helm upgrade --install cloud-adapter charts/cloud-adapter -n kube-system -f adapters/local/values.yaml --wait
kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$NAMESPACE"
kubectl label namespace "$NAMESPACE" pod-security.kubernetes.io/enforce=restricted --overwrite

echo "==> Step 2: Install charts/backstage and run helm test"
helm dependency build charts/backstage >/dev/null
helm upgrade --install backstage charts/backstage -n "$NAMESPACE" \
  -f adapters/local/values.yaml -f charts/backstage/values-local.yaml --wait --timeout 5m
helm test backstage -n "$NAMESPACE" --timeout 2m

echo "==> Step 3: Port-forward Backstage service and verify Catalog + Scaffolder APIs"
kubectl -n "$NAMESPACE" port-forward svc/backstage "${LOCAL_PORT}:7007" >/tmp/backstage-pf.log 2>&1 &
PF_PID=$!

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthcheck" >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthcheck" | python3 -c '
import json, sys
h = json.load(sys.stdin)
assert h["status"] == "ok", h
assert h["entities"] == 14, h
assert h["templates"] == 1, h
print("ok   healthcheck:", h)
'

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/api/catalog/entities?filter=kind=Component" | python3 -c '
import json, sys
items = json.load(sys.stdin)
names = sorted(e["metadata"]["name"] for e in items)
assert len(names) == 8, names
assert "release-hold-desk-frontend" in names, names
assert "foundation-ui" in names, names
print("ok   catalog components:", len(names))
'

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/api/scaffolder/v2/templates" | python3 -c '
import json, sys
data = json.load(sys.stdin)
assert len(data["items"]) == 1, data
assert data["items"][0]["metadata"]["name"] == "golden-path-platform-service", data
print("ok   scaffolder template discovered:", data["items"][0]["metadata"]["name"])
'

echo "==> Step 4 (positive): Scaffolder dry-run accepts valid governed service"
curl -fsS -X POST "http://127.0.0.1:${LOCAL_PORT}/api/scaffolder/v2/dry-run" \
  -H "content-type: application/json" \
  -d '{"templateRef":"template:default/golden-path-platform-service","values":{"repoName":"release-ledger-audit","profile":"release","owner":"platform-foundation","serviceType":"service","imageTag":"22-alpine"}}' | python3 -c '
import json, sys
res = json.load(sys.stdin)
assert res["status"] == "ok", res
assert "charts/ledger-audit/Chart.yaml" in res["generatedFiles"], res
assert res["governanceChecks"]["namingGrammar"] == "pass", res
print("ok   scaffolder dry-run generated:", res["generatedFiles"])
'

echo "==> Step 5 (negative): Scaffolder dry-run refuses non-grammar repo name and :latest tag"
BAD_CODE="$(curl -sS -o /tmp/backstage-neg1.json -w '%{http_code}' -X POST "http://127.0.0.1:${LOCAL_PORT}/api/scaffolder/v2/dry-run" \
  -H "content-type: application/json" \
  -d '{"templateRef":"template:default/golden-path-platform-service","values":{"repoName":"Invalid_Repo","profile":"release","owner":"platform-foundation","serviceType":"service","imageTag":"latest"}}')"
test "$BAD_CODE" -eq 400 || { echo "FAIL: expected 400 on invalid scaffolder input, got $BAD_CODE"; cat /tmp/backstage-neg1.json; exit 1; }
echo "ok   negative scaffolder dry-run refused with HTTP 400"

MISS_CODE="$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:${LOCAL_PORT}/api/catalog/entities/by-name/component/default/unknown-entity")"
test "$MISS_CODE" -eq 404 || { echo "FAIL: expected 404 for unknown catalog entity, got $MISS_CODE"; exit 1; }
echo "ok   unknown catalog entity returned HTTP 404"

echo "backstage-kind-e2e: ok"

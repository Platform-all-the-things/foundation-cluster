#!/usr/bin/env bash
# End-to-end verification of real upstream Backstage catalog and scaffolder on a kind cluster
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

echo "==> Step 0 (negative guards): Chart refuses unpinned and :latest images"
helm dependency build charts/backstage >/dev/null
if helm template neg charts/backstage -f adapters/local/values.yaml -f charts/backstage/values-local.yaml --set image.digest= >/dev/null 2>&1; then
  echo "FAIL: charts/backstage rendered with unpinned image.digest="
  exit 1
fi
echo "ok   guard refused unpinned image digest"

if helm template neg charts/backstage -f adapters/local/values.yaml -f charts/backstage/values-local.yaml --set image.tag=latest >/dev/null 2>&1; then
  echo "FAIL: charts/backstage rendered with image.tag=latest"
  exit 1
fi
echo "ok   guard refused :latest image tag"

echo "==> Step 1: Install cloud-adapter and create restricted namespace $NAMESPACE"
helm upgrade --install cloud-adapter charts/cloud-adapter -n kube-system -f adapters/local/values.yaml --wait
kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$NAMESPACE"
kubectl label namespace "$NAMESPACE" pod-security.kubernetes.io/enforce=restricted --overwrite

echo "==> Step 2: Install real upstream Backstage chart and run helm test"
helm upgrade --install backstage charts/backstage -n "$NAMESPACE" \
  -f adapters/local/values.yaml -f charts/backstage/values-local.yaml --wait --timeout 5m
helm test backstage -n "$NAMESPACE" --timeout 3m

echo "==> Step 3: Port-forward Backstage service and verify Catalog + Scaffolder APIs"
kubectl -n "$NAMESPACE" port-forward svc/backstage "${LOCAL_PORT}:7007" >/tmp/backstage-pf.log 2>&1 &
PF_PID=$!

for _ in $(seq 1 40); do
  if curl -fsS "http://127.0.0.1:${LOCAL_PORT}/api/catalog/entities/by-name/template/default/golden-path-platform-service" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/healthcheck" >/dev/null
echo "ok   /healthcheck returned HTTP 200"

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/api/catalog/entities?filter=kind=component" | python3 -c '
import json, sys
items = json.load(sys.stdin)
names = sorted(e["metadata"]["name"] for e in items)
assert len(names) == 8, names
assert "release-hold-desk-frontend" in names, names
assert "release-hold-desk-backend" in names, names
assert "foundation-ui" in names, names
print("ok   catalog components:", len(names))
'

curl -fsS "http://127.0.0.1:${LOCAL_PORT}/api/catalog/entities?filter=kind=api" | python3 -c '
import json, sys
items = json.load(sys.stdin)
names = sorted(e["metadata"]["name"] for e in items)
assert names == ["erp-mock-api", "hold-desk-backend-api"], names
print("ok   catalog APIs:", names)
'

echo "==> Step 4 (positive): Real Backstage Scaffolder dry-run accepts valid governed service"
python3 - "$LOCAL_PORT" <<'PY'
import json, sys, urllib.request

port = sys.argv[1]
base = f"http://127.0.0.1:{port}"
with urllib.request.urlopen(f"{base}/api/catalog/entities/by-name/template/default/golden-path-platform-service") as r:
    tpl = json.loads(r.read())

req = urllib.request.Request(
    f"{base}/api/scaffolder/v2/dry-run",
    data=json.dumps({
        "template": tpl,
        "values": {
            "repoName": "release-ledger-audit",
            "profile": "release",
            "owner": "platform-foundation",
            "serviceType": "service",
            "imageTag": "22-alpine",
        },
        "directoryContents": [],
    }).encode(),
    headers={"content-type": "application/json"},
    method="POST",
)
with urllib.request.urlopen(req) as r:
    assert r.status == 200, r.status
    body = json.loads(r.read())
    paths = [f["path"] for f in body.get("directoryContents", [])]
    assert "catalog-info.yaml" in paths, paths
    print("ok   scaffolder dry-run generated:", paths)
PY

echo "==> Step 5 (negative): Real Backstage Scaffolder dry-run refuses invalid repoName and :latest tag"
python3 - "$LOCAL_PORT" <<'PY'
import json, sys, urllib.error, urllib.request

port = sys.argv[1]
base = f"http://127.0.0.1:{port}"
with urllib.request.urlopen(f"{base}/api/catalog/entities/by-name/template/default/golden-path-platform-service") as r:
    tpl = json.loads(r.read())

cases = [
    ("invalid repoName", {"repoName": "Invalid_Repo", "profile": "release", "owner": "platform-foundation", "serviceType": "service", "imageTag": "22-alpine"}),
    ("latest imageTag", {"repoName": "release-ledger-audit", "profile": "release", "owner": "platform-foundation", "serviceType": "service", "imageTag": "latest"}),
]
for label, vals in cases:
    req = urllib.request.Request(
        f"{base}/api/scaffolder/v2/dry-run",
        data=json.dumps({"template": tpl, "values": vals, "directoryContents": []}).encode(),
        headers={"content-type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req) as r:
            raise AssertionError(f"{label}: expected HTTP 400, got {r.status}")
    except urllib.error.HTTPError as e:
        assert e.code == 400, f"{label}: expected HTTP 400, got {e.code}"
        print(f"ok   negative scaffolder dry-run ({label}) refused with HTTP 400")
PY

MISS_CODE="$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:${LOCAL_PORT}/api/catalog/entities/by-name/component/default/unknown-entity")"
test "$MISS_CODE" -eq 404 || { echo "FAIL: expected 404 for unknown catalog entity, got $MISS_CODE"; exit 1; }
echo "ok   unknown catalog entity returned HTTP 404"

echo "backstage-kind-e2e: ok"

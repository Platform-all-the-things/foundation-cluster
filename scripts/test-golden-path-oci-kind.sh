#!/usr/bin/env bash
# End-to-end verification of Row 14 (1.1): golden-path scaffolding consuming platform-service
# from a local OCI registry (registry:2) on kind with zero vendored copy, plus drift negative tests.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="$(mktemp -d)"
REG_NAME="oci-chart-reg-$$"
NS="golden-path-oci-test"

cleanup() {
  docker rm -f "$REG_NAME" >/dev/null 2>&1 || true
  kubectl delete ns "$NS" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "=== 1. Start local OCI registry (registry:2) ==="
docker run -d --rm --name "$REG_NAME" -p 127.0.0.1:5000:5000 registry:2 >/dev/null

for i in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:5000/v2/ >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
curl -fsS http://127.0.0.1:5000/v2/ >/dev/null

echo "=== 2. Package and push platform-service library chart to local OCI registry ==="
helm package "$ROOT_DIR/charts/platform-service" --destination "$WORK_DIR/pkg"
helm push --plain-http "$WORK_DIR/pkg/platform-service-0.1.0.tgz" oci://127.0.0.1:5000/charts

echo "=== 3. Scaffold golden-path service without vendored platform-service ==="
SVC_DIR="$WORK_DIR/workspace/demo-golden-svc"
bash "$ROOT_DIR/scripts/scaffold-service.sh" \
  --name demo-golden-svc \
  --repo release-app-demo-golden \
  --out "$SVC_DIR" \
  --chart-repo oci://127.0.0.1:5000/charts

helm dependency update --plain-http "$SVC_DIR"

echo "=== 4. Positive drift check (unvendored OCI dependency matches canonical chart) ==="
bash "$ROOT_DIR/scripts/check-platform-service-drift.sh" --oci "$SVC_DIR"

echo "=== 5. Helm lint, kind install in PodSecurity restricted namespace, and helm test ==="
helm lint "$SVC_DIR" -f "$ROOT_DIR/adapters/local/values.yaml" --set global.environment=local
kubectl create ns "$NS"
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite

helm install demo-golden-svc "$SVC_DIR" \
  --namespace "$NS" \
  -f "$ROOT_DIR/adapters/local/values.yaml" \
  --set global.environment=local \
  --wait --timeout 120s

helm test demo-golden-svc --namespace "$NS" --timeout 90s

echo "=== 6. Negative test 1: modified vendored platform-service copy must fail drift check ==="
VENDORED_DIR="$WORK_DIR/vendored-copy"
cp -R "$ROOT_DIR/charts/platform-service" "$VENDORED_DIR"
# Positive baseline on unmodified vendored copy
bash "$ROOT_DIR/scripts/check-platform-service-drift.sh" --vendored "$VENDORED_DIR"
# Tamper with a template in the vendored copy
echo "# unauthorized local edit" >> "$VENDORED_DIR/templates/_workload.tpl"
if bash "$ROOT_DIR/scripts/check-platform-service-drift.sh" --vendored "$VENDORED_DIR" >/dev/null 2>&1; then
  echo "FAIL: modified vendored copy was unexpectedly accepted" >&2
  exit 1
fi
echo "OK (negative 1): modified vendored platform-service copy refused"

echo "=== 7. Negative test 2: Chart.yaml using file:// vendored path must fail OCI check ==="
mkdir -p "$WORK_DIR/bad-file-dep"
BAD_CHART_DIR="$WORK_DIR/bad-file-dep/demo-bad-svc"
cp -R "$SVC_DIR" "$BAD_CHART_DIR"
sed -i 's|oci://127.0.0.1:5000/charts|file://../platform-service|g' "$BAD_CHART_DIR/Chart.yaml"
if bash "$ROOT_DIR/scripts/check-platform-service-drift.sh" --oci "$BAD_CHART_DIR" >/dev/null 2>&1; then
  echo "FAIL: file:// dependency was unexpectedly accepted" >&2
  exit 1
fi
echo "OK (negative 2): file:// vendored dependency refused"

echo "=== 8. Negative test 3: tampered OCI tarball in charts/ must fail drift check ==="
mkdir -p "$WORK_DIR/tampered-tgz"
TAMPER_DIR="$WORK_DIR/tampered-tgz/demo-tamper-svc"
cp -R "$SVC_DIR" "$TAMPER_DIR"
mkdir -p "$WORK_DIR/repack"
tar -xzf "$TAMPER_DIR/charts/platform-service-0.1.0.tgz" -C "$WORK_DIR/repack"
echo "# tampered" >> "$WORK_DIR/repack/platform-service/templates/_helpers.tpl"
tar -czf "$TAMPER_DIR/charts/platform-service-0.1.0.tgz" -C "$WORK_DIR/repack" platform-service
if bash "$ROOT_DIR/scripts/check-platform-service-drift.sh" --oci "$TAMPER_DIR" >/dev/null 2>&1; then
  echo "FAIL: tampered platform-service tarball was unexpectedly accepted" >&2
  exit 1
fi
echo "OK (negative 3): tampered OCI platform-service tarball refused"

echo "ALL GOLDEN-PATH OCI + DRIFT CHECKS PASSED"

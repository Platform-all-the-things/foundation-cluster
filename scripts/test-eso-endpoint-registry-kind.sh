#!/usr/bin/env bash
# End-to-end verification of capability row 5.2 on kind:
#   1. Canonical endpoint registry unit tests and chart-values sync check (FE/BE/MCP URLs).
#   2. Negative Helm template guard checks (latest, unpinned digest, fake outside local,
#      plain http outside local, unknown consumer endpoint).
#   3. External Secrets Operator 2.15.0 (chart sha256 verified) installed on kind.
#   4. charts/eso-endpoint-registry installed with ESO enabled (local fake provider
#      SecretStore + ExternalSecret materializing a test Secret).
#   5. helm test runs in a restricted pod verifying FE/BE/MCP endpoint resolution,
#      unknown-endpoint refusal, and mounted ESO-materialized test Secret.
#   6. Negative test: ExternalSecret pointing at a missing remote key fails (no Secret
#      materialized and Ready=False).
#   7. Negative test: unknown endpoint and mismatched MCP URL refused by registry check.
set -euo pipefail
cd "$(dirname "$0")/.."

ESO_VERSION="2.15.0"
ESO_SHA256="ed94d41cc67e392ea45e370345eb491b0fdc21387f1aaaefcf8e2e6c85089e1d"
ESO_NS="foundation-external-secrets"
NS="${ESO_REGISTRY_NAMESPACE:-foundation-eso-reg}"
TMP="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "==> Step 0: Canonical endpoint registry unit tests and chart sync check"
python3 -m unittest discover -s tests/eso_endpoint_registry -p "test_*.py" -v
python3 scripts/check_endpoint_registry.py \
  --registry config/endpoint-registry.yaml \
  --chart-values charts/eso-endpoint-registry/values.yaml \
  --check-endpoint "hold-desk-frontend=http://hold-desk-frontend.release-hold-desk.svc.cluster.local:8080" \
  --check-endpoint "hold-desk-backend=http://hold-desk-backend.release-hold-desk.svc.cluster.local:3001" \
  --check-endpoint "hold-desk-mcp=http://hold-desk-mcp.release-hold-desk.svc.cluster.local:3002"
echo "ok   FE/BE/MCP endpoint URLs resolve against canonical endpoint registry"

echo "==> Step 1: Negative Helm template guard checks"
expect_template_fail() {
  local why="$1"; shift
  if helm template neg charts/eso-endpoint-registry "$@" >/dev/null 2>&1; then
    echo "FAIL guard: $why (rendered, should be refused)"
    exit 1
  fi
  echo "ok   guard: $why"
}
expect_template_fail "latest tag refused" \
  -f adapters/local/values.yaml -f charts/eso-endpoint-registry/values-local.yaml --set image.tag=latest
expect_template_fail "unpinned digest refused" \
  -f adapters/local/values.yaml -f charts/eso-endpoint-registry/values-local.yaml --set image.digest=
expect_template_fail "fake provider in production refused" \
  -f adapters/gke/values.yaml -f charts/eso-endpoint-registry/values-production.yaml --set eso.provider=fake
expect_template_fail "plain http endpoint in staging refused" \
  -f adapters/gke/values.yaml -f charts/eso-endpoint-registry/values-staging.yaml \
  --set endpointRegistry.endpoints.hold-desk-mcp.url=http://plain.staging.invalid
expect_template_fail "unknown endpoint referenced by consumer refused" \
  -f adapters/local/values.yaml -f charts/eso-endpoint-registry/values-local.yaml \
  --set endpointRegistry.consumers.mcp.endpoint=does-not-exist

# Also verify kubernetes-provider rendering succeeds cleanly for local
helm template k8s-mode charts/eso-endpoint-registry \
  -f adapters/local/values.yaml -f charts/eso-endpoint-registry/values-local.yaml \
  --set eso.enabled=true --set eso.provider=kubernetes >/dev/null
echo "ok   template: kubernetes-provider SecretStore renders cleanly"

echo "==> Step 2: Negative CLI checks (unknown endpoint and spoofed URL refused)"
if python3 scripts/check_endpoint_registry.py \
  --registry config/endpoint-registry.yaml \
  --check-endpoint "unknown-service=http://unknown.invalid:9999" >/dev/null 2>&1; then
  echo "FAIL negative: unknown endpoint was accepted"
  exit 1
fi
echo "ok   negative: unknown endpoint refused"

if python3 scripts/check_endpoint_registry.py \
  --registry config/endpoint-registry.yaml \
  --check-endpoint "hold-desk-mcp=http://spoofed-mcp.invalid:3002" >/dev/null 2>&1; then
  echo "FAIL negative: mismatched MCP endpoint URL was accepted"
  exit 1
fi
echo "ok   negative: mismatched MCP endpoint URL refused"

echo "==> Step 3: Install pinned External Secrets Operator ${ESO_VERSION} (sha256 verified)"
helm repo add external-secrets https://charts.external-secrets.io >/dev/null 2>&1 || true
helm repo update external-secrets >/dev/null
helm pull external-secrets/external-secrets --version "$ESO_VERSION" -d "$TMP" >/dev/null
echo "${ESO_SHA256}  ${TMP}/external-secrets-${ESO_VERSION}.tgz" | sha256sum -c -
helm upgrade --install external-secrets "${TMP}/external-secrets-${ESO_VERSION}.tgz" \
  -n "$ESO_NS" --create-namespace --wait --timeout 5m >/dev/null
for dep in external-secrets external-secrets-webhook external-secrets-cert-controller; do
  kubectl -n "$ESO_NS" rollout status "deploy/$dep" --timeout=180s >/dev/null
done
echo "ok   External Secrets Operator ${ESO_VERSION} ready"

echo "==> Step 4: Create restricted namespace and install charts/eso-endpoint-registry with ESO enabled"
kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

# Retry install briefly while ESO validating webhook finishes warming up.
for _ in 1 2 3 4 5 6; do
  if helm upgrade --install eso-endpoint-registry charts/eso-endpoint-registry \
    -n "$NS" \
    -f adapters/local/values.yaml \
    -f charts/eso-endpoint-registry/values-local.yaml \
    --set eso.enabled=true \
    --wait --timeout 5m; then
    break
  fi
  sleep 10
done

echo "==> Step 5: Assert SecretStore Ready=True, ExternalSecret Ready=True, and materialized Secret value"
for _ in $(seq 1 30); do
  store_ready="$(kubectl -n "$NS" get secretstore eso-endpoint-registry-store -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
  es_ready="$(kubectl -n "$NS" get externalsecret eso-endpoint-registry-sync -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
  if [ "$store_ready" = "True" ] && [ "$es_ready" = "True" ]; then
    break
  fi
  sleep 2
done
test "$store_ready" = "True" || { echo "FAIL: SecretStore Ready=$store_ready"; kubectl -n "$NS" get secretstore -o yaml; exit 1; }
test "$es_ready" = "True" || { echo "FAIL: ExternalSecret Ready=$es_ready"; kubectl -n "$NS" get externalsecret -o yaml; exit 1; }

actual_val="$(kubectl -n "$NS" get secret eso-endpoint-registry-materialized -o jsonpath='{.data.erp-dsn}' | base64 -d)"
test "$actual_val" = "demo-sync-v1" || { echo "FAIL: materialized secret has unexpected value '$actual_val'"; exit 1; }
echo "ok   ESO SecretStore and ExternalSecret materialized Secret eso-endpoint-registry-materialized"

echo "==> Step 6: Run helm test (verifies FE/BE/MCP endpoint resolution, unknown endpoint refusal, and mounted ESO Secret)"
helm test eso-endpoint-registry -n "$NS" --logs --timeout 3m
echo "ok   helm test eso-endpoint-registry passed"

echo "==> Step 7 (negative): ExternalSecret referencing a missing key must fail (no Secret created, Ready=False)"
cat <<'EOF' | kubectl -n "$NS" apply -f -
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: eso-missing-key-negative
spec:
  refreshInterval: "5s"
  secretStoreRef:
    kind: SecretStore
    name: eso-endpoint-registry-store
  target:
    name: eso-missing-key-target
    creationPolicy: Owner
  data:
    - secretKey: erp-dsn
      remoteRef:
        key: "demo/missing-key-does-not-exist"
EOF

neg_ready=""
for _ in $(seq 1 20); do
  neg_ready="$(kubectl -n "$NS" get externalsecret eso-missing-key-negative -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
  if [ "$neg_ready" = "False" ]; then
    break
  fi
  sleep 2
done
test "$neg_ready" = "False" || { echo "FAIL negative: missing-key ExternalSecret Ready=$neg_ready (expected False)"; kubectl -n "$NS" get externalsecret eso-missing-key-negative -o yaml; exit 1; }
if kubectl -n "$NS" get secret eso-missing-key-target >/dev/null 2>&1; then
  echo "FAIL negative: Secret eso-missing-key-target was created despite missing remote key"
  exit 1
fi
echo "ok   negative: missing secret key refused (Ready=False, no target Secret materialized)"

echo "eso-endpoint-registry kind test: ok"

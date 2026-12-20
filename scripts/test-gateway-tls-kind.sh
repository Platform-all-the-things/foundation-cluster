#!/usr/bin/env bash
# End-to-end verification of capability row 7.1 (doable slice) on kind:
# Gateway API CRDs + cert-manager (self-signed Issuer) + agentgateway controller +
# charts/gateway-tls (Gateway HTTPS listener + HTTPRoute + helm test) +
# negative test (HTTPRoute targeting a missing backend reports ResolvedRefs=False / BackendNotFound).
set -euo pipefail
cd "$(dirname "$0")/.."

NS="${GATEWAY_TLS_NAMESPACE:-release-platform-gateway}"
CERT_MANAGER_NS="foundation-cert-manager"
AGENTGATEWAY_NS="foundation-agentgateway"
TMP="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP"
}
trap cleanup EXIT

# Pinned upstream versions and integrity hashes (matching platform-bom.yaml for Gateway API & agentgateway).
GATEWAY_API_URL="https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.1/standard-install.yaml"
GATEWAY_API_SHA256="cf9ea2a1d53aec68bacc6cc47985cdd8143b6fb217ef6e6944693555acb67f54"
CERT_MANAGER_CHART="oci://quay.io/jetstack/charts/cert-manager"
CERT_MANAGER_VERSION="v1.22.0"
CERT_MANAGER_SHA256="32282a777ad6a5719960dc9792877520bfa209dd5344e27f642860f28bd19301"
AGENTGW_CRDS_CHART="oci://cr.agentgateway.dev/charts/agentgateway-crds"
AGENTGW_CHART="oci://cr.agentgateway.dev/charts/agentgateway"
AGENTGW_VERSION="v1.8.1"

echo "==> Step 0: Negative template guard checks for charts/gateway-tls"
expect_fail() {
  local why="$1"; shift
  if helm template neg charts/gateway-tls "$@" >/dev/null 2>&1; then
    echo "FAIL guard: $why (rendered, should be refused)"
    exit 1
  fi
  echo "ok   guard: $why"
}
expect_fail "latest tag refused" \
  -f adapters/local/values.yaml -f charts/gateway-tls/values-local.yaml --set image.tag=latest
expect_fail "unpinned digest refused" \
  -f adapters/local/values.yaml -f charts/gateway-tls/values-local.yaml --set image.digest=
expect_fail "gateway without certManager or existingSecret refused" \
  -f adapters/local/values.yaml -f charts/gateway-tls/values-local.yaml --set gateway.enabled=true --set certManager.enabled=false
expect_fail "gateway non-Terminate TLS mode refused" \
  -f adapters/local/values.yaml -f charts/gateway-tls/values-local.yaml --set gateway.enabled=true --set certManager.enabled=true --set gateway.tls.mode=Passthrough
expect_fail "sandbox profile in staging refused" \
  -f adapters/gke/values.yaml -f charts/gateway-tls/values-staging.yaml --set global.org.profile=sandbox

echo "==> Step 1: Install cloud-adapter and ensure restricted namespaces"
helm upgrade --install cloud-adapter charts/cloud-adapter -n kube-system -f adapters/local/values.yaml --wait >/dev/null
for ns in "$NS" "$CERT_MANAGER_NS" "$AGENTGATEWAY_NS"; do
  kubectl get ns "$ns" >/dev/null 2>&1 || kubectl create ns "$ns"
done
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

echo "==> Step 2: Install pinned Gateway API CRDs (v1.7.1, sha256 verified)"
curl -fsSLo "$TMP/gateway-api.yaml" "$GATEWAY_API_URL"
echo "${GATEWAY_API_SHA256}  ${TMP}/gateway-api.yaml" | sha256sum -c -
kubectl apply --server-side -f "$TMP/gateway-api.yaml" >/dev/null
kubectl wait --for=condition=Established crd/gateways.gateway.networking.k8s.io crd/httproutes.gateway.networking.k8s.io --timeout=60s >/dev/null
echo "ok   Gateway API CRDs v1.7.1 established"

echo "==> Step 3: Install pinned cert-manager (${CERT_MANAGER_VERSION}, sha256 verified)"
helm pull "$CERT_MANAGER_CHART" --version "$CERT_MANAGER_VERSION" -d "$TMP" >/dev/null
echo "${CERT_MANAGER_SHA256}  ${TMP}/cert-manager-${CERT_MANAGER_VERSION}.tgz" | sha256sum -c -
helm upgrade --install cert-manager "$TMP/cert-manager-${CERT_MANAGER_VERSION}.tgz" \
  -n "$CERT_MANAGER_NS" \
  --set crds.enabled=true \
  --wait --timeout 5m >/dev/null
kubectl wait --for=condition=Established crd/issuers.cert-manager.io crd/certificates.cert-manager.io --timeout=60s >/dev/null
echo "ok   cert-manager ${CERT_MANAGER_VERSION} ready"

echo "==> Step 4: Install pinned agentgateway controller (${AGENTGW_VERSION})"
helm upgrade --install agentgateway-crds "$AGENTGW_CRDS_CHART" --version "$AGENTGW_VERSION" \
  -n "$AGENTGATEWAY_NS" --wait --timeout 3m >/dev/null
helm upgrade --install agentgateway "$AGENTGW_CHART" --version "$AGENTGW_VERSION" \
  -n "$AGENTGATEWAY_NS" -f releases/agent-layer/values/agentgateway.yaml \
  --set podSecurityContext.runAsNonRoot=true \
  --set podSecurityContext.seccompProfile.type=RuntimeDefault \
  --set securityContext.allowPrivilegeEscalation=false \
  --set securityContext.readOnlyRootFilesystem=true \
  --set securityContext.runAsNonRoot=true \
  --set "securityContext.capabilities.drop[0]=ALL" \
  --wait --timeout 5m >/dev/null
kubectl -n "$AGENTGATEWAY_NS" rollout status deploy --timeout=180s >/dev/null
echo "ok   agentgateway ${AGENTGW_VERSION} ready"

echo "==> Step 5: Install charts/gateway-tls with cert-manager + Gateway HTTPS + HTTPRoute"
helm upgrade --install gateway-tls charts/gateway-tls \
  -n "$NS" \
  -f adapters/local/values.yaml \
  -f charts/gateway-tls/values-local.yaml \
  --set certManager.enabled=true \
  --set gateway.enabled=true \
  --wait --timeout 5m

echo "==> Step 6: Assert cert-manager Certificate Ready=True and TLS Secret populated"
kubectl -n "$NS" wait --for=condition=Ready certificate/gateway-tls-cert --timeout=120s >/dev/null
kubectl -n "$NS" get secret gateway-tls-tls -o jsonpath='{.data.tls\.crt}' | grep -q .
echo "ok   Certificate Ready=True and Secret gateway-tls-tls populated"

echo "==> Step 7: Assert Gateway Programmed=True and HTTPRoute Accepted=True + ResolvedRefs=True"
kubectl -n "$NS" wait --for=condition=Programmed gateway/gateway-tls-gw --timeout=120s >/dev/null

for _ in $(seq 1 30); do
  accepted="$(kubectl -n "$NS" get httproute gateway-tls-route -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}' 2>/dev/null || true)"
  resolved="$(kubectl -n "$NS" get httproute gateway-tls-route -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].status}' 2>/dev/null || true)"
  if [ "$accepted" = "True" ] && [ "$resolved" = "True" ]; then
    break
  fi
  sleep 2
done
test "$accepted" = "True" || { echo "FAIL: HTTPRoute Accepted=$accepted"; kubectl -n "$NS" get httproute gateway-tls-route -o yaml; exit 1; }
test "$resolved" = "True" || { echo "FAIL: HTTPRoute ResolvedRefs=$resolved"; kubectl -n "$NS" get httproute gateway-tls-route -o yaml; exit 1; }
echo "ok   HTTPRoute gateway-tls-route Accepted=True and ResolvedRefs=True"

echo "==> Step 8: Run helm test (verifies backend, self-signed X.509 cert, and HTTPS routing)"
helm test gateway-tls -n "$NS" --logs --timeout 3m
echo "ok   helm test gateway-tls passed"

echo "==> Step 9 (negative): Apply HTTPRoute pointing to missing backend and assert rejection/not-resolved status"
kubectl -n "$NS" apply -f tests/gateway-tls/missing-backend-route.yaml >/dev/null
neg_resolved=""
neg_reason=""
for _ in $(seq 1 30); do
  neg_resolved="$(kubectl -n "$NS" get httproute gateway-tls-missing-backend -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].status}' 2>/dev/null || true)"
  neg_reason="$(kubectl -n "$NS" get httproute gateway-tls-missing-backend -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].reason}' 2>/dev/null || true)"
  if [ "$neg_resolved" = "False" ]; then
    break
  fi
  sleep 2
done
if [ "$neg_resolved" != "False" ]; then
  echo "FAIL: missing-backend HTTPRoute did not report ResolvedRefs=False (got status=${neg_resolved:-empty}, reason=${neg_reason:-empty})"
  kubectl -n "$NS" get httproute gateway-tls-missing-backend -o yaml
  exit 1
fi
echo "ok   negative HTTPRoute reported ResolvedRefs=False (reason: ${neg_reason})"

echo "==> Step 10 (negative runtime): Verify HTTPS call to /missing-backend is refused (HTTP 500)"
kubectl -n "$NS" get secret gateway-tls-tls -o jsonpath='{.data.tls\.crt}' | base64 -d > "$TMP/ca.crt"
kubectl -n "$NS" port-forward svc/gateway-tls-gw 18443:8443 >/tmp/gw-pf.log 2>&1 &
PF_PID=$!
trap 'kill "$PF_PID" >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
for _ in $(seq 1 20); do
  if curl -sS --cacert "$TMP/ca.crt" --resolve "gateway-tls.local.invalid:18443:127.0.0.1" \
    "https://gateway-tls.local.invalid:18443/api/ping" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
MISS_CODE="$(curl -sS -o /dev/null -w '%{http_code}' --cacert "$TMP/ca.crt" \
  --resolve "gateway-tls.local.invalid:18443:127.0.0.1" \
  "https://gateway-tls.local.invalid:18443/missing-backend")"
if [ "$MISS_CODE" -lt 400 ] || [ "$MISS_CODE" -ge 600 ]; then
  echo "FAIL: expected 4xx/5xx refusal for /missing-backend, got HTTP $MISS_CODE"
  exit 1
fi
echo "ok   negative runtime: HTTPS /missing-backend refused with HTTP $MISS_CODE"

echo "gateway-tls-kind: ok"

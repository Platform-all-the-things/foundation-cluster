#!/usr/bin/env bash
# End-to-end verification of capability row 55 on kind:
# Per-agent quotas, rate limits, and circuit breakers at the gateway using
# pinned Gateway API CRDs + agentgateway v1.8.1 + Envoy outlier-detection proxy.
set -euo pipefail
cd "$(dirname "$0")/.."

NS="${AGENT_GW_POLICY_NAMESPACE:-release-platform-gateway}"
AGENTGATEWAY_NS="foundation-agentgateway"
TMP="$(mktemp -d)"
PF_GW_PID=""
PF_BE_PID=""
cleanup() {
  [ -n "$PF_GW_PID" ] && kill "$PF_GW_PID" >/dev/null 2>&1 || true
  [ -n "$PF_BE_PID" ] && kill "$PF_BE_PID" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT

# Pinned upstream versions and integrity hashes (matching platform-bom.yaml).
GATEWAY_API_URL="https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.1/standard-install.yaml"
GATEWAY_API_SHA256="cf9ea2a1d53aec68bacc6cc47985cdd8143b6fb217ef6e6944693555acb67f54"
AGENTGW_CRDS_CHART="oci://cr.agentgateway.dev/charts/agentgateway-crds"
AGENTGW_CHART="oci://cr.agentgateway.dev/charts/agentgateway"
AGENTGW_VERSION="v1.8.1"

echo "==> Step 0: Run render-guard unit tests (positive + negative quota/rate-limit/image guards)"
python3 -m unittest discover -s tests/agent-gateway-policy -p "test_*.py" -v

echo "==> Step 1: Install cloud-adapter and ensure PodSecurity restricted namespaces"
helm upgrade --install cloud-adapter charts/cloud-adapter -n kube-system -f adapters/local/values.yaml --wait >/dev/null
for ns in "$NS" "$AGENTGATEWAY_NS"; do
  kubectl get ns "$ns" >/dev/null 2>&1 || kubectl create ns "$ns"
done
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

echo "==> Step 2: Install pinned Gateway API CRDs (v1.7.1, sha256 verified)"
curl -fsSLo "$TMP/gateway-api.yaml" "$GATEWAY_API_URL"
echo "${GATEWAY_API_SHA256}  ${TMP}/gateway-api.yaml" | sha256sum -c -
kubectl apply --server-side -f "$TMP/gateway-api.yaml" >/dev/null
kubectl wait --for=condition=Established crd/gateways.gateway.networking.k8s.io crd/httproutes.gateway.networking.k8s.io --timeout=60s >/dev/null
echo "ok   Gateway API CRDs v1.7.1 established"

echo "==> Step 3: Install pinned agentgateway controller (${AGENTGW_VERSION})"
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

echo "==> Step 4: Install charts/agent-gateway-policy with per-agent rate limit, quota, and circuit breaker"
helm upgrade --install agent-gateway-policy charts/agent-gateway-policy \
  -n "$NS" \
  -f adapters/local/values.yaml \
  -f charts/agent-gateway-policy/values-local.yaml \
  --set gateway.enabled=true \
  --set policy.rateLimit.requests=3 \
  --set policy.rateLimit.burst=0 \
  --set policy.rateLimit.unit=Seconds \
  --set policy.quota.requests=5 \
  --set policy.quota.burst=0 \
  --set policy.quota.unit=Hours \
  --set policy.circuitBreaker.consecutiveFailures=3 \
  --set policy.circuitBreaker.baseEjectionTime=5s \
  --wait --timeout 5m

echo "==> Step 5: Assert Gateway Programmed=True and HTTPRoute Accepted=True + ResolvedRefs=True"
kubectl -n "$NS" wait --for=condition=Programmed gateway/agent-gateway-policy-gw --timeout=120s >/dev/null
for _ in $(seq 1 30); do
  accepted="$(kubectl -n "$NS" get httproute agent-gateway-policy-route -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}' 2>/dev/null || true)"
  resolved="$(kubectl -n "$NS" get httproute agent-gateway-policy-route -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].status}' 2>/dev/null || true)"
  if [ "$accepted" = "True" ] && [ "$resolved" = "True" ]; then
    break
  fi
  sleep 2
done
test "$accepted" = "True" || { echo "FAIL: HTTPRoute Accepted=$accepted"; kubectl -n "$NS" get httproute agent-gateway-policy-route -o yaml; exit 1; }
test "$resolved" = "True" || { echo "FAIL: HTTPRoute ResolvedRefs=$resolved"; kubectl -n "$NS" get httproute agent-gateway-policy-route -o yaml; exit 1; }
echo "ok   Gateway Programmed=True and HTTPRoute Accepted=True + ResolvedRefs=True"

echo "==> Step 6: Run helm test"
helm test agent-gateway-policy -n "$NS" --logs --timeout 3m
echo "ok   helm test agent-gateway-policy passed"

echo "==> Step 7: Port-forward gateway and backend admin services and run live policy verification"
kubectl -n "$NS" port-forward svc/agent-gateway-policy-gw 18080:8080 >"$TMP/gw-pf.log" 2>&1 &
PF_GW_PID=$!
kubectl -n "$NS" port-forward svc/agent-gateway-policy-backend 18081:80 >"$TMP/be-pf.log" 2>&1 &
PF_BE_PID=$!

for _ in $(seq 1 20); do
  if curl -fsS http://127.0.0.1:18081/healthz >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

python3 tests/agent-gateway-policy/verify_gateway_policy.py \
  --gateway-url http://127.0.0.1:18080 \
  --backend-url http://127.0.0.1:18081 \
  --host agent-gateway.local.invalid \
  --rate-limit 3 \
  --quota 5 \
  --cb-failures 3 \
  --cb-ejection-seconds 5

echo "agent-gateway-policy-kind: ok"

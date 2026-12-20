#!/usr/bin/env bash
# End-to-end verification of capability row A5 (certificate and key lifecycle harness) on kind:
#   1. Unit tests for scripts/verify_tls_cert.py (valid, expired, wrong-SAN, near-expiry, corrupt PEM)
#   2. Install pinned Gateway API CRDs, cert-manager, agentgateway, and charts/gateway-tls
#   3. Capture live Gateway TLS cert serial + fingerprint and verify SAN
#   4. Run continuous HTTPS probes while forcing a cert-manager renewal in-place
#   5. Prove the Gateway serves the NEW cert (serial + fingerprint changed) with zero downtime
#   6. Negative tests:
#      - verifier rejects wrong-SAN against live Gateway cert
#      - verifier rejects an expired cert
#      - Certificate/rotation targeting a missing Issuer stays Ready=False without issuing a secret
set -euo pipefail
cd "$(dirname "$0")/.."

NS="${GATEWAY_TLS_NAMESPACE:-release-platform-gateway}"
CERT_MANAGER_NS="foundation-cert-manager"
AGENTGATEWAY_NS="foundation-agentgateway"
HOST="gateway-tls.local.invalid"
PF_PORT="18444"
TMP="$(mktemp -d)"
PF_PID=""
PROBE_PID=""
cleanup() {
  if [ -n "$PROBE_PID" ]; then
    kill "$PROBE_PID" >/dev/null 2>&1 || true
    wait "$PROBE_PID" >/dev/null 2>&1 || true
  fi
  if [ -n "$PF_PID" ]; then
    kill "$PF_PID" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

# Pinned upstream versions and integrity hashes (matching scripts/test-gateway-tls-kind.sh).
GATEWAY_API_URL="https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.1/standard-install.yaml"
GATEWAY_API_SHA256="cf9ea2a1d53aec68bacc6cc47985cdd8143b6fb217ef6e6944693555acb67f54"
CERT_MANAGER_CHART="oci://quay.io/jetstack/charts/cert-manager"
CERT_MANAGER_VERSION="v1.22.0"
CERT_MANAGER_SHA256="32282a777ad6a5719960dc9792877520bfa209dd5344e27f642860f28bd19301"
AGENTGW_CRDS_CHART="oci://cr.agentgateway.dev/charts/agentgateway-crds"
AGENTGW_CHART="oci://cr.agentgateway.dev/charts/agentgateway"
AGENTGW_VERSION="v1.8.1"

fetch_live_cert() {
  local out="$1"
  # Retried: right after the gateway programs, the data plane can reset the first connections.
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if openssl s_client -connect "127.0.0.1:${PF_PORT}" -servername "$HOST" </dev/null 2>/dev/null \
      | openssl x509 -outform PEM > "$out" 2>/dev/null && [ -s "$out" ]; then
      return 0
    fi
    sleep 2
  done
  echo "FAIL could not read a certificate from the gateway on port ${PF_PORT}" >&2
  return 1
}

echo "==> Step 0: Run certificate verifier unit tests (positive + negative)"
python3 -m unittest discover -s tests/cert_lifecycle -v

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

echo "==> Step 5: Install charts/gateway-tls and wait for Certificate, Gateway, HTTPRoute"
helm upgrade --install gateway-tls charts/gateway-tls \
  -n "$NS" \
  -f adapters/local/values.yaml \
  -f charts/gateway-tls/values-local.yaml \
  --set certManager.enabled=true \
  --set gateway.enabled=true \
  --wait --timeout 5m
kubectl -n "$NS" wait --for=condition=Ready certificate/gateway-tls-cert --timeout=120s >/dev/null
kubectl -n "$NS" wait --for=condition=Programmed gateway/gateway-tls-gw --timeout=120s >/dev/null

echo "==> Step 6: Port-forward Gateway and verify initial TLS cert served"
kubectl -n "$NS" port-forward svc/gateway-tls-gw "${PF_PORT}:8443" >"$TMP/gw-pf.log" 2>&1 &
PF_PID=$!
# Warm-up: the gateway must answer 200 before the test starts. A dead port-forward is restarted, and a gateway that never answers fails here with its logs.
WARM=0
for _ in $(seq 1 90); do
  code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 3 --resolve "${HOST}:${PF_PORT}:127.0.0.1" "https://${HOST}:${PF_PORT}/api/ping" 2>/dev/null || true)"
  if [ "$code" = "200" ]; then WARM=1; break; fi
  if ! kill -0 "$PF_PID" 2>/dev/null; then
    kubectl -n "$NS" port-forward svc/gateway-tls-gw "${PF_PORT}:8443" >"$TMP/gw-pf.log" 2>&1 &
    PF_PID=$!
  fi
  sleep 1
done
if [ "$WARM" != 1 ]; then
  echo "FAIL gateway did not answer 200 within 90s (last status ${code:-none})" >&2
  cat "$TMP/gw-pf.log" >&2 || true
  exit 1
fi

fetch_live_cert "$TMP/cert-before.pem"
BEFORE_JSON="$(python3 scripts/verify_tls_cert.py --cert "$TMP/cert-before.pem" --expected-san "$HOST")"
BEFORE_SERIAL="$(echo "$BEFORE_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["serial"])')"
BEFORE_FP="$(echo "$BEFORE_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["fingerprint_sha256"])')"
BEFORE_REV="$(kubectl -n "$NS" get certificate gateway-tls-cert -o jsonpath='{.status.revision}')"
echo "ok   initial cert serial=${BEFORE_SERIAL} revision=${BEFORE_REV}"

echo "==> Step 7: Start continuous zero-downtime HTTPS probe loop and force cert-manager renewal"
PROBE_LOG="$TMP/probes.log"
: > "$PROBE_LOG"
STOP_FILE="$TMP/stop-probes"
(
  while [ ! -f "$STOP_FILE" ]; do
    code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 \
      --resolve "${HOST}:${PF_PORT}:127.0.0.1" \
      "https://${HOST}:${PF_PORT}/api/ping" || echo "000")"
    echo "$(date -u +%H:%M:%S.%3N) ${code}" >> "$PROBE_LOG"
    sleep 0.25
  done
) &
PROBE_PID=$!

# Trigger an in-place cert-manager renewal by setting the Issuing condition via status subresource
# (the same API call `cmctl renew` uses; zero secret deletion, zero downtime).
NOW_RFC3339="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
kubectl -n "$NS" patch certificate gateway-tls-cert --subresource=status --type=merge \
  -p "{\"status\":{\"conditions\":[{\"type\":\"Issuing\",\"status\":\"True\",\"reason\":\"ManuallyTriggered\",\"message\":\"A5 lifecycle harness forced renewal\",\"lastTransitionTime\":\"${NOW_RFC3339}\"}]}}" >/dev/null

# Wait for revision to increment and Certificate to return to Ready=True.
NEW_REV="$BEFORE_REV"
for _ in $(seq 1 60); do
  NEW_REV="$(kubectl -n "$NS" get certificate gateway-tls-cert -o jsonpath='{.status.revision}' 2>/dev/null || echo "$BEFORE_REV")"
  ready="$(kubectl -n "$NS" get certificate gateway-tls-cert -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
  if [ "$NEW_REV" != "$BEFORE_REV" ] && [ "$ready" = "True" ]; then
    break
  fi
  sleep 2
done
if [ "$NEW_REV" = "$BEFORE_REV" ]; then
  echo "FAIL: cert-manager did not increment certificate revision (still ${BEFORE_REV})"
  kubectl -n "$NS" describe certificate gateway-tls-cert
  exit 1
fi
echo "ok   cert-manager rotated certificate revision ${BEFORE_REV} -> ${NEW_REV}"

# Wait until the live Gateway serves the new certificate serial.
AFTER_SERIAL="$BEFORE_SERIAL"
for _ in $(seq 1 60); do
  fetch_live_cert "$TMP/cert-after.pem" || true
  if [ -s "$TMP/cert-after.pem" ]; then
    AFTER_JSON="$(python3 scripts/verify_tls_cert.py --cert "$TMP/cert-after.pem" --expected-san "$HOST" 2>/dev/null || true)"
    if [ -n "$AFTER_JSON" ]; then
      AFTER_SERIAL="$(echo "$AFTER_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["serial"])')"
      AFTER_FP="$(echo "$AFTER_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["fingerprint_sha256"])')"
      if [ "$AFTER_SERIAL" != "$BEFORE_SERIAL" ] && [ "$AFTER_FP" != "$BEFORE_FP" ]; then
        break
      fi
    fi
  fi
  sleep 2
done

touch "$STOP_FILE"
wait "$PROBE_PID" || true
PROBE_PID=""

if [ "$AFTER_SERIAL" = "$BEFORE_SERIAL" ]; then
  echo "FAIL: Gateway is still serving old certificate serial ${BEFORE_SERIAL}"
  exit 1
fi
echo "ok   Gateway now serves NEW cert serial=${AFTER_SERIAL} (was ${BEFORE_SERIAL})"

TOTAL_PROBES="$(wc -l < "$PROBE_LOG")"
BAD_PROBES="$(awk '$2 != "200" {count++} END {print count+0}' "$PROBE_LOG")"
echo "ok   zero-downtime check: ${TOTAL_PROBES} HTTPS probes during renewal, ${BAD_PROBES} non-200"
if [ "$TOTAL_PROBES" -lt 5 ]; then
  echo "FAIL: too few probes recorded (${TOTAL_PROBES})"
  exit 1
fi
if [ "$BAD_PROBES" -ne 0 ]; then
  echo "FAIL: observed ${BAD_PROBES} failed HTTPS probes during renewal:"
  awk '$2 != "200"' "$PROBE_LOG" | head -20
  exit 1
fi

echo "==> Step 8 (negative): Verifier rejects wrong-SAN against live rotated cert"
if python3 scripts/verify_tls_cert.py --cert "$TMP/cert-after.pem" --expected-san "wrong-san.local.invalid" >/dev/null 2>&1; then
  echo "FAIL: verifier unexpectedly accepted wrong SAN"
  exit 1
fi
echo "ok   negative: verifier rejected wrong SAN on live cert"

echo "==> Step 9 (negative): Rotation with missing Issuer fails loudly and emits no TLS secret"
kubectl -n "$NS" apply -f tests/cert_lifecycle/missing-issuer-certificate.yaml >/dev/null
sleep 10
MISS_READY="$(kubectl -n "$NS" get certificate gateway-tls-missing-issuer-cert -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
if [ "$MISS_READY" = "True" ]; then
  echo "FAIL: Certificate with missing Issuer unexpectedly became Ready=True"
  exit 1
fi
if kubectl -n "$NS" get secret gateway-tls-missing-issuer-tls >/dev/null 2>&1; then
  echo "FAIL: TLS Secret was created despite missing Issuer"
  exit 1
fi
echo "ok   negative: missing-issuer Certificate stayed Ready=${MISS_READY:-Unknown} with no secret created"

echo "cert-lifecycle-kind: ok"

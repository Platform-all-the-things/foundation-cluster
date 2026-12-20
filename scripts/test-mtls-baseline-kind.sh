#!/usr/bin/env bash
# End-to-end verification of mTLS between services in kind (charts/mtls-baseline):
# - Profile-based toggle: off for local, on for staging and production
# - cert-manager-issued CA, server cert, and client cert (mesh-free mTLS)
# - Positive: authenticated client with valid cert-manager cert succeeds (HTTP 200)
# - Negative 1: client without a certificate is refused at TLS handshake
# - Negative 2: client with a certificate from another (rogue) CA is refused
# - Negative 3: client with an expired certificate signed by the real CA is refused
set -euo pipefail
cd "$(dirname "$0")/.."

NS="${MTLS_NAMESPACE:-foundation-mtls}"
LOCAL_NS="foundation-mtls-local"
CERT_MANAGER_NS="foundation-cert-manager"
NODE_IMAGE="docker.io/library/node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400"

CERT_MANAGER_CHART="oci://quay.io/jetstack/charts/cert-manager"
CERT_MANAGER_VERSION="v1.22.0"
CERT_MANAGER_SHA256="32282a777ad6a5719960dc9792877520bfa209dd5344e27f642860f28bd19301"

TMP="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "==> Step 0: Profile toggle and guard checks for charts/mtls-baseline"
helm template mtls-local charts/mtls-baseline -f adapters/local/values.yaml -f charts/mtls-baseline/values-local.yaml \
  | grep -q 'value: "false"' || { echo "FAIL: local profile should set MTLS_ENABLED=false"; exit 1; }
echo "ok   profile: local disables mTLS"

helm template mtls-staging charts/mtls-baseline -f adapters/local/values.yaml -f charts/mtls-baseline/values-staging.yaml \
  | grep -q 'value: "true"' || { echo "FAIL: staging profile should set MTLS_ENABLED=true"; exit 1; }
echo "ok   profile: staging enables mTLS"

helm template mtls-prod charts/mtls-baseline -f adapters/local/values.yaml -f charts/mtls-baseline/values-production.yaml \
  | grep -q 'value: "true"' || { echo "FAIL: production profile should set MTLS_ENABLED=true"; exit 1; }
echo "ok   profile: production enables mTLS"

expect_fail() {
  local why="$1"; shift
  if helm template neg charts/mtls-baseline "$@" >/dev/null 2>&1; then
    echo "FAIL guard: $why (rendered, should be refused)"
    exit 1
  fi
  echo "ok   guard: $why"
}

expect_fail "production with mtls.enabled=false refused" \
  -f adapters/gke/values.yaml -f charts/mtls-baseline/values-production.yaml --set mtls.enabled=false
expect_fail "certManager.enabled without mtls.enabled refused" \
  -f adapters/local/values.yaml -f charts/mtls-baseline/values-local.yaml --set certManager.enabled=true
expect_fail "latest image tag refused" \
  -f adapters/local/values.yaml -f charts/mtls-baseline/values-local.yaml --set image.tag=latest
expect_fail "unpinned image digest refused" \
  -f adapters/local/values.yaml -f charts/mtls-baseline/values-local.yaml --set image.digest=

echo "==> Step 1: Ensure restricted namespaces"
for ns in "$NS" "$LOCAL_NS" "$CERT_MANAGER_NS"; do
  kubectl get ns "$ns" >/dev/null 2>&1 || kubectl create ns "$ns"
done
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null
kubectl label ns "$LOCAL_NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

echo "==> Step 2: Verify local profile installs and passes helm test with mTLS off"
helm upgrade --install mtls-local charts/mtls-baseline \
  -n "$LOCAL_NS" \
  -f adapters/local/values.yaml \
  -f charts/mtls-baseline/values-local.yaml \
  --wait --timeout 3m
helm test mtls-local -n "$LOCAL_NS" --logs --timeout 2m
echo "ok   local profile helm test passed (mTLS disabled)"

echo "==> Step 3: Install pinned cert-manager (${CERT_MANAGER_VERSION}, sha256 verified)"
helm pull "$CERT_MANAGER_CHART" --version "$CERT_MANAGER_VERSION" -d "$TMP" >/dev/null
echo "${CERT_MANAGER_SHA256}  ${TMP}/cert-manager-${CERT_MANAGER_VERSION}.tgz" | sha256sum -c -
helm upgrade --install cert-manager "$TMP/cert-manager-${CERT_MANAGER_VERSION}.tgz" \
  -n "$CERT_MANAGER_NS" \
  --set crds.enabled=true \
  --wait --timeout 5m >/dev/null
kubectl wait --for=condition=Established crd/issuers.cert-manager.io crd/certificates.cert-manager.io --timeout=60s >/dev/null
echo "ok   cert-manager ${CERT_MANAGER_VERSION} ready"

echo "==> Step 4: Install charts/mtls-baseline with staging profile (mTLS on) + cert-manager"
helm upgrade --install mtls-baseline charts/mtls-baseline \
  -n "$NS" \
  -f adapters/local/values.yaml \
  -f charts/mtls-baseline/values-staging.yaml \
  --set certManager.enabled=true \
  --wait --timeout 5m

kubectl -n "$NS" wait --for=condition=Ready \
  certificate/mtls-baseline-ca \
  certificate/mtls-baseline-server \
  certificate/mtls-baseline-client \
  --timeout=120s >/dev/null
kubectl -n "$NS" rollout status deploy/mtls-baseline --timeout=120s >/dev/null
echo "ok   cert-manager CA, server, and client certificates Ready and server deployed"

echo "==> Step 5 (positive): Authenticated mTLS call succeeds via helm test"
helm test mtls-baseline -n "$NS" --logs --timeout 2m
echo "ok   positive: authenticated mTLS client succeeded"

run_probe() {
  local pod_name="$1"
  local secret_name="$2"
  local with_client_cert="$3"
  local expect="$4"
  local label="$5"

  kubectl -n "$NS" delete pod "$pod_name" --ignore-not-found --wait=true >/dev/null 2>&1 || true

  local client_env=""
  if [ "$with_client_cert" = "true" ]; then
    client_env='
        - name: CLIENT_CERT
          value: /etc/mtls-client/tls.crt
        - name: CLIENT_KEY
          value: /etc/mtls-client/tls.key'
  fi

  kubectl -n "$NS" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${pod_name}
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    fsGroup: 1000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: probe
      image: ${NODE_IMAGE}
      command: ["node", "/app/client.mjs"]
      env:
        - name: MTLS_ENABLED
          value: "true"
        - name: TARGET_URL
          value: "https://mtls-baseline.${NS}.svc.cluster.local:8443/ping"
        - name: CA_CERT
          value: /etc/mtls-client/ca.crt${client_env}
      resources:
        requests: { cpu: 20m, memory: 32Mi }
        limits: { cpu: 100m, memory: 96Mi }
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        runAsNonRoot: true
        capabilities:
          drop: ["ALL"]
      volumeMounts:
        - name: app
          mountPath: /app
          readOnly: true
        - name: certs
          mountPath: /etc/mtls-client
          readOnly: true
  volumes:
    - name: app
      configMap:
        name: mtls-baseline-app
    - name: certs
      secret:
        secretName: ${secret_name}
EOF

  local phase=""
  for _ in $(seq 1 60); do
    phase="$(kubectl -n "$NS" get pod "$pod_name" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    if [ "$phase" = "Succeeded" ] || [ "$phase" = "Failed" ]; then
      break
    fi
    sleep 2
  done
  local logs
  logs="$(kubectl -n "$NS" logs "$pod_name" 2>&1 || true)"
  echo "  [$label] phase=${phase} logs=${logs}"
  kubectl -n "$NS" delete pod "$pod_name" --ignore-not-found >/dev/null 2>&1 || true

  if [ "$expect" = "pass" ]; then
    if [ "$phase" != "Succeeded" ]; then
      echo "FAIL: $label expected Succeeded, got $phase"
      exit 1
    fi
  else
    if [ "$phase" != "Failed" ]; then
      echo "FAIL: $label expected Failed (TLS refusal), got $phase"
      exit 1
    fi
    if ! echo "$logs" | grep -q "TLS_ERROR"; then
      echo "FAIL: $label expected TLS_ERROR in logs, got: $logs"
      exit 1
    fi
  fi
  echo "ok   $label"
}

echo "==> Step 6 (negative 1): Client without a certificate is refused"
run_probe "mtls-neg-no-cert" "mtls-baseline-client-tls" "false" "fail" "negative: client without certificate refused"

echo "==> Step 7 (negative 2): Client with certificate from another (rogue) CA is refused"
kubectl -n "$NS" get secret mtls-baseline-ca-tls -o jsonpath='{.data.tls\.crt}' | base64 -d > "$TMP/trusted-ca.crt"
kubectl -n "$NS" get secret mtls-baseline-ca-tls -o jsonpath='{.data.tls\.key}' | base64 -d > "$TMP/trusted-ca.key"

openssl ecparam -name prime256v1 -genkey -noout -out "$TMP/rogue-ca.key"
openssl req -x509 -new -key "$TMP/rogue-ca.key" -sha256 -days 1 \
  -subj "/CN=rogue-untrusted-ca.invalid" -out "$TMP/rogue-ca.crt"
openssl ecparam -name prime256v1 -genkey -noout -out "$TMP/rogue-client.key"
openssl req -new -key "$TMP/rogue-client.key" \
  -subj "/CN=rogue-client.invalid" -out "$TMP/rogue-client.csr"
openssl x509 -req -in "$TMP/rogue-client.csr" -CA "$TMP/rogue-ca.crt" -CAkey "$TMP/rogue-ca.key" \
  -CAcreateserial -out "$TMP/rogue-client.crt" -days 1 -sha256

kubectl -n "$NS" create secret generic mtls-neg-wrong-ca \
  --from-file=ca.crt="$TMP/trusted-ca.crt" \
  --from-file=tls.crt="$TMP/rogue-client.crt" \
  --from-file=tls.key="$TMP/rogue-client.key" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

run_probe "mtls-neg-wrong-ca" "mtls-neg-wrong-ca" "true" "fail" "negative: client signed by rogue CA refused"

echo "==> Step 8 (negative 3): Client with expired certificate from trusted CA is refused"
mkdir -p "$TMP/ca/newcerts"
: > "$TMP/ca/index.txt"
echo "1000" > "$TMP/ca/serial"
cat > "$TMP/ca/openssl.cnf" <<EOF
[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = ${TMP}/ca
new_certs_dir     = ${TMP}/ca/newcerts
database          = ${TMP}/ca/index.txt
serial            = ${TMP}/ca/serial
private_key       = ${TMP}/trusted-ca.key
certificate       = ${TMP}/trusted-ca.crt
default_md        = sha256
policy            = policy_loose
x509_extensions   = client_ext

[ policy_loose ]
commonName        = supplied

[ client_ext ]
basicConstraints  = CA:FALSE
keyUsage          = digitalSignature
extendedKeyUsage  = clientAuth
EOF

openssl ecparam -name prime256v1 -genkey -noout -out "$TMP/expired-client.key"
openssl req -new -key "$TMP/expired-client.key" \
  -subj "/CN=expired-client.foundation.invalid" -out "$TMP/expired-client.csr"
openssl ca -batch -config "$TMP/ca/openssl.cnf" \
  -startdate 20200101000000Z -enddate 20200102000000Z \
  -in "$TMP/expired-client.csr" -out "$TMP/expired-client.crt" >/dev/null 2>&1

kubectl -n "$NS" create secret generic mtls-neg-expired \
  --from-file=ca.crt="$TMP/trusted-ca.crt" \
  --from-file=tls.crt="$TMP/expired-client.crt" \
  --from-file=tls.key="$TMP/expired-client.key" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

run_probe "mtls-neg-expired" "mtls-neg-expired" "true" "fail" "negative: expired client certificate refused"

echo "mtls-baseline-kind: ok"

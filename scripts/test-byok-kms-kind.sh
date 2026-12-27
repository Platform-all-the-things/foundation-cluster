#!/usr/bin/env bash
# End-to-end verification of customer-managed keys (BYOK) hooks and local transit KMS stand-in in kind:
# - Values-level interface for per-client key references (Postgres storage, object storage, secrets)
# - Negative render guards: missing key references or provider mismatches fail helm template
# - Positive renders for local, GCP, Azure, and AWS key reference formats
# - Kind E2E: envelope encrypt/decrypt, key rotation, key disable -> unreadable (403), key revoke -> unreadable (410)
set -euo pipefail
cd "$(dirname "$0")/.."

NS="${BYOK_NAMESPACE:-foundation-byok}"
NODE_IMAGE="docker.io/library/node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400"

PG_KEY="kms://client-northwind/postgres-storage"
OBJ_KEY="kms://client-northwind/object-storage"
SEC_KEY="kms://client-northwind/secrets"

echo "==> Step 0: Negative template guard checks for charts/byok-kms"
expect_fail() {
  local why="$1"; shift
  if helm template neg charts/byok-kms "$@" >/dev/null 2>&1; then
    echo "FAIL guard: $why (rendered, should be refused)"
    exit 1
  fi
  echo "ok   guard: $why"
}

expect_fail "missing postgresStorage.keyRef refused" \
  -f adapters/local/values.yaml -f charts/byok-kms/values-staging.yaml \
  --set byok.keys.postgresStorage.keyRef=
expect_fail "missing objectStorage.keyRef refused" \
  -f adapters/local/values.yaml -f charts/byok-kms/values-staging.yaml \
  --set byok.keys.objectStorage.keyRef=
expect_fail "missing secrets.keyRef refused" \
  -f adapters/local/values.yaml -f charts/byok-kms/values-staging.yaml \
  --set byok.keys.secrets.keyRef=
expect_fail "production with byok.enabled=false refused" \
  -f adapters/gke/values.yaml -f charts/byok-kms/values-production.yaml \
  --set byok.enabled=false
expect_fail "gcp provider with aws arn keyRef refused" \
  -f adapters/gke/values.yaml -f charts/byok-kms/values-staging.yaml \
  --set byok.provider=gcp \
  --set byok.keys.postgresStorage.keyRef="arn:aws:kms:ap-southeast-1:123456789012:key/1234abcd"
expect_fail "azure provider with local kms keyRef refused" \
  -f adapters/aks/values.yaml -f charts/byok-kms/values-staging.yaml \
  --set byok.provider=azure
expect_fail "aws provider with gcp keyRef refused" \
  -f adapters/eks/values.yaml -f charts/byok-kms/values-staging.yaml \
  --set byok.provider=aws \
  --set byok.keys.secrets.keyRef="projects/demo-proj/locations/global/keyRings/ring1/cryptoKeys/k1"

echo "==> Step 1: Positive cloud keyRef interface renders (GCP, Azure, AWS)"
helm template byok-gcp charts/byok-kms -f adapters/gke/values.yaml -f charts/byok-kms/values-production.yaml \
  --set byok.provider=gcp \
  --set byok.keys.postgresStorage.keyRef="projects/northwind-prod/locations/asia-southeast1/keyRings/platform/cryptoKeys/pg-storage" \
  --set byok.keys.objectStorage.keyRef="projects/northwind-prod/locations/asia-southeast1/keyRings/platform/cryptoKeys/obj-storage" \
  --set byok.keys.secrets.keyRef="projects/northwind-prod/locations/asia-southeast1/keyRings/platform/cryptoKeys/secrets" \
  >/dev/null
echo "ok   GCP BYOK keyRef interface renders"

helm template byok-azure charts/byok-kms -f adapters/aks/values.yaml -f charts/byok-kms/values-production.yaml \
  --set byok.provider=azure \
  --set byok.keys.postgresStorage.keyRef="https://northwind-kv.vault.azure.net/keys/pg-storage" \
  --set byok.keys.objectStorage.keyRef="https://northwind-kv.vault.azure.net/keys/obj-storage" \
  --set byok.keys.secrets.keyRef="https://northwind-kv.vault.azure.net/keys/secrets" \
  >/dev/null
echo "ok   Azure BYOK keyRef interface renders"

helm template byok-aws charts/byok-kms -f adapters/eks/values.yaml -f charts/byok-kms/values-production.yaml \
  --set byok.provider=aws \
  --set byok.keys.postgresStorage.keyRef="arn:aws:kms:ap-southeast-1:123456789012:key/pg-storage-01" \
  --set byok.keys.objectStorage.keyRef="arn:aws:kms:ap-southeast-1:123456789012:key/obj-storage-01" \
  --set byok.keys.secrets.keyRef="arn:aws:kms:ap-southeast-1:123456789012:key/secrets-01" \
  >/dev/null
echo "ok   AWS BYOK keyRef interface renders"

echo "==> Step 2: Install charts/byok-kms with local KMS stand-in in PodSecurity restricted namespace"
kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

helm upgrade --install byok-kms charts/byok-kms \
  -n "$NS" \
  -f adapters/local/values.yaml \
  -f charts/byok-kms/values-local.yaml \
  --set global.environment=local \
  --set byok.provider=local \
  --set localKms.enabled=true \
  --set byok.keys.postgresStorage.keyRef="$PG_KEY" \
  --set byok.keys.objectStorage.keyRef="$OBJ_KEY" \
  --set byok.keys.secrets.keyRef="$SEC_KEY" \
  --wait --timeout 3m

kubectl -n "$NS" rollout status deploy/byok-kms --timeout=120s >/dev/null
echo "ok   byok-kms deployed in restricted namespace $NS"

echo "==> Step 3: Run helm test"
helm test byok-kms -n "$NS" --logs --timeout 2m
echo "ok   helm test byok-kms passed"

echo "==> Step 4: Verify envelope encryption, key rotation, disable, and revoke in kind"
kubectl -n "$NS" delete pod byok-lifecycle-verify --ignore-not-found --wait=true >/dev/null 2>&1 || true
kubectl -n "$NS" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: byok-lifecycle-verify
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
    - name: verify
      image: ${NODE_IMAGE}
      env:
        - name: KMS_URL
          value: "http://byok-kms.${NS}.svc.cluster.local:8200"
        - name: PG_KEY
          value: "${PG_KEY}"
        - name: OBJ_KEY
          value: "${OBJ_KEY}"
        - name: SEC_KEY
          value: "${SEC_KEY}"
      command:
        - node
        - -e
        - |
          const base = process.env.KMS_URL;
          const pgKey = process.env.PG_KEY;
          const objKey = process.env.OBJ_KEY;
          const secKey = process.env.SEC_KEY;

          async function req(path, body) {
            const res = await fetch(base + path, {
              method: "POST",
              headers: { "content-type": "application/json" },
              body: JSON.stringify(body)
            });
            return { status: res.status, json: await res.json() };
          }
          function assert(cond, msg) {
            if (!cond) { console.error("FAIL:", msg); process.exit(1); }
          }

          (async () => {
            // 1. Encrypt/decrypt all 3 targets (Postgres storage, object storage, secrets)
            const pgV1 = await req("/v1/encrypt", { keyRef: pgKey, plaintext: "pg-wal-block-001" });
            assert(pgV1.status === 200 && pgV1.json.version === 1, "pg v1 encrypt failed");
            const objV1 = await req("/v1/encrypt", { keyRef: objKey, plaintext: "audit-bundle-001" });
            assert(objV1.status === 200, "obj encrypt failed");
            const secV1 = await req("/v1/encrypt", { keyRef: secKey, plaintext: "erp-token-placeholder" });
            assert(secV1.status === 200, "sec encrypt failed");

            const decObj = await req("/v1/decrypt", { keyRef: objKey, ciphertext: objV1.json.ciphertext });
            assert(decObj.status === 200 && decObj.json.plaintext === "audit-bundle-001", "obj decrypt mismatch");
            console.log("ok   positive: all 3 BYOK key targets encrypted and decrypted");

            // 2. Rotate Postgres key (v1 -> v2); both v1 and v2 remain readable while enabled
            const rot = await req("/v1/rotate", { keyRef: pgKey });
            assert(rot.status === 200 && rot.json.version === 2, "rotate failed");
            const pgV2 = await req("/v1/encrypt", { keyRef: pgKey, plaintext: "pg-wal-block-002" });
            assert(pgV2.status === 200 && pgV2.json.version === 2, "pg v2 encrypt failed");
            const decPgV1 = await req("/v1/decrypt", { keyRef: pgKey, ciphertext: pgV1.json.ciphertext });
            const decPgV2 = await req("/v1/decrypt", { keyRef: pgKey, ciphertext: pgV2.json.ciphertext });
            assert(decPgV1.status === 200 && decPgV1.json.plaintext === "pg-wal-block-001", "pg v1 decrypt after rotate failed");
            assert(decPgV2.status === 200 && decPgV2.json.plaintext === "pg-wal-block-002", "pg v2 decrypt failed");
            console.log("ok   positive: key rotation v1 -> v2 preserves decryption of v1 and v2 ciphertexts");

            // 3. Negative: disable Postgres key -> both v1 and v2 ciphertexts become unreadable (403)
            const dis = await req("/v1/disable", { keyRef: pgKey });
            assert(dis.status === 200 && dis.json.state === "disabled", "disable failed");
            const failV1 = await req("/v1/decrypt", { keyRef: pgKey, ciphertext: pgV1.json.ciphertext });
            const failV2 = await req("/v1/decrypt", { keyRef: pgKey, ciphertext: pgV2.json.ciphertext });
            assert(failV1.status === 403 && failV1.json.error === "key_disabled" && !failV1.json.plaintext, "disabled key decrypted v1");
            assert(failV2.status === 403 && failV2.json.error === "key_disabled" && !failV2.json.plaintext, "disabled key decrypted v2");
            console.log("ok   negative: disabled key refuses decrypt (HTTP 403 key_disabled)");

            // 4. Negative: revoke secrets key -> key material wiped, ciphertext permanently unreadable (410)
            const rev = await req("/v1/revoke", { keyRef: secKey });
            assert(rev.status === 200 && rev.json.state === "revoked", "revoke failed");
            const failSec = await req("/v1/decrypt", { keyRef: secKey, ciphertext: secV1.json.ciphertext });
            assert(failSec.status === 410 && failSec.json.error === "key_revoked" && !failSec.json.plaintext, "revoked key decrypted");
            console.log("ok   negative: revoked key refuses decrypt (HTTP 410 key_revoked)");

            // 5. Negative: unknown key reference refused (404)
            const unk = await req("/v1/encrypt", { keyRef: "kms://client-northwind/missing-key", plaintext: "x" });
            assert(unk.status === 404 && unk.json.error === "key_not_found", "unknown key was not refused");
            console.log("ok   negative: unknown key reference refused (HTTP 404 key_not_found)");
          })().catch((e) => { console.error(e); process.exit(1); });
      resources:
        requests: { cpu: 20m, memory: 32Mi }
        limits: { cpu: 100m, memory: 96Mi }
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        runAsNonRoot: true
        capabilities:
          drop: ["ALL"]
EOF

PHASE=""
for _ in $(seq 1 60); do
  PHASE="$(kubectl -n "$NS" get pod byok-lifecycle-verify -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  if [ "$PHASE" = "Succeeded" ] || [ "$PHASE" = "Failed" ]; then
    break
  fi
  sleep 2
done
kubectl -n "$NS" logs byok-lifecycle-verify || true
kubectl -n "$NS" delete pod byok-lifecycle-verify --ignore-not-found >/dev/null 2>&1 || true
test "$PHASE" = "Succeeded" || { echo "FAIL: byok-lifecycle-verify pod ended in phase=$PHASE"; exit 1; }

echo "byok-kms-kind: ok"

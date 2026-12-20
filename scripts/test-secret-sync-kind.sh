#!/usr/bin/env bash
# External Secrets Operator on kind with the fake provider, plus the endpoint registry.
# 1 ESO 2.15.0 installs (chart sha256 verified)
# 2 an ExternalSecret materialises a Secret with the stored value
# 3 an ExternalSecret that points at a key the store does not have never produces a Secret and reports an error
# 4 the endpoint registry ConfigMap serves the endpoint names
# 5 rotating the value in the store reaches the Secret on the next refresh
set -euo pipefail
cd "$(dirname "$0")/.."
ESO_VERSION=2.15.0
ESO_SHA=ed94d41cc67e392ea45e370345eb491b0fdc21387f1aaaefcf8e2e6c85089e1d
NS=secret-sync-test
T="$(mktemp -d)"; trap 'rm -rf "$T"; kubectl delete ns "$NS" --ignore-not-found --wait=false >/dev/null 2>&1 || true' EXIT
die() { echo "FAIL $*"; kubectl get externalsecrets,secretstores,secrets -n "$NS" 2>&1 | head -20; exit 1; }
ok() { echo "ok   $*"; }

helm repo add external-secrets https://charts.external-secrets.io >/dev/null
helm pull external-secrets/external-secrets --version "$ESO_VERSION" -d "$T"
echo "$ESO_SHA  $T/external-secrets-$ESO_VERSION.tgz" | sha256sum -c -
helm install external-secrets "$T/external-secrets-$ESO_VERSION.tgz" -n external-secrets --create-namespace --wait --timeout 5m
for d in external-secrets external-secrets-webhook external-secrets-cert-controller; do
  kubectl -n external-secrets rollout status "deploy/$d" --timeout=180s
done
ok "External Secrets Operator $ESO_VERSION is running"

kubectl create ns "$NS"
SET=(-f adapters/local/values.yaml --set enabled=true --set global.environment=local
  --set 'store.fake.data[0].key=demo/db-password' --set 'store.fake.data[0].value=s3cret-one'
  --set 'externalSecrets[0].name=db-credentials' --set 'externalSecrets[0].refreshInterval=5s'
  --set 'externalSecrets[0].data[0].secretKey=password' --set 'externalSecrets[0].data[0].remoteKey=demo/db-password'
  --set 'externalSecrets[1].name=missing-credentials' --set 'externalSecrets[1].refreshInterval=5s'
  --set 'externalSecrets[1].data[0].secretKey=password' --set 'externalSecrets[1].data[0].remoteKey=demo/not-in-the-store')
# The webhook can take a moment to admit the first ESO resources.
for i in 1 2 3 4 5 6; do helm upgrade --install secret-sync charts/secret-sync -n "$NS" "${SET[@]}" && break; sleep 10; done

for i in $(seq 1 30); do kubectl get secret db-credentials -n "$NS" >/dev/null 2>&1 && break; sleep 2; done
got="$(kubectl get secret db-credentials -n "$NS" -o jsonpath='{.data.password}' | base64 -d)"
[ "$got" = "s3cret-one" ] || die "Secret db-credentials has value '$got'"
ok "ExternalSecret synced the stored value into a Secret"

sleep 10
kubectl get secret missing-credentials -n "$NS" >/dev/null 2>&1 && die "a Secret was created for a key the store does not have"
reason="$(kubectl get externalsecret missing-credentials -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')"
[ "$reason" = "False" ] || die "missing-credentials is Ready=$reason, expected False"
ok "unknown remote key: no Secret, ExternalSecret not Ready"

helm upgrade secret-sync charts/secret-sync -n "$NS" "${SET[@]/s3cret-one/s3cret-two}" >/dev/null
for i in $(seq 1 40); do
  got="$(kubectl get secret db-credentials -n "$NS" -o jsonpath='{.data.password}' | base64 -d)"
  [ "$got" = "s3cret-two" ] && break; sleep 3
done
[ "$got" = "s3cret-two" ] || die "rotation did not reach the Secret (still '$got')"
ok "rotated value reached the Secret on refresh"

helm upgrade --install endpoint-registry charts/endpoint-registry -n "$NS" -f adapters/local/values.yaml --set global.environment=local
url="$(kubectl get cm platform-endpoints -n "$NS" -o jsonpath='{.data.otlp-http}')"
[ "$url" = "http://otel-collector.foundation-observability:4318" ] || die "otlp-http endpoint is '$url'"
kubectl get cm platform-endpoints -n "$NS" -o jsonpath='{.data.index\.json}' | python3 -c "import json,sys; d=json.load(sys.stdin); assert set(d)=={'otlp-http','litellm','secret-store'} and all(v['owner'] for v in d.values())"
ok "endpoint registry serves every named endpoint with an owner"
echo "secret-sync kind test: ok"

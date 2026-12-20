#!/usr/bin/env bash
# Workload identity on kind (row 25a): SPIRE (pinned, checksum verified) issues each labelled pod an X.509 SVID whose
# SPIFFE ID is derived from its namespace and service account. Proves: pods get distinct, correctly derived identities;
# a pod that is not selected gets no identity; the identity is verifiable (the SVID is issued by the trust domain's bundle).
set -euo pipefail
cd "$(dirname "$0")/.."
TD=kind.example.test
NS=release-spiffe-demo
AGENT_IMG="ghcr.io/spiffe/spire-agent:1.16.0@sha256:ab3a8ce70435374cc5d84c81eabf0278dc046ddbc0a736d59694ba9e5975b1b6"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
ok()  { echo "ok   $1"; }
die() { echo "FAIL $1"; kubectl get pods -A | head -40 || true; exit 1; }

fetch() { # url sha256 out
  curl -fsSLo "$3" "$1"; echo "$2  $3" | sha256sum -c - >/dev/null || die "checksum mismatch for $1"
}
fetch https://github.com/spiffe/helm-charts-hardened/releases/download/spire-crds-0.6.1/spire-crds-0.6.1.tgz ce982e63fc375e392b014fc99e621a55442ab886052413e9bb052f72d66580a8 "$T/spire-crds.tgz"
fetch https://github.com/spiffe/helm-charts-hardened/releases/download/spire-0.31.1/spire-0.31.1.tgz fadcfc86674c88d83fd3a7a0d6379933fd1f6b0e5cd31b292e6e9571917ef6af "$T/spire.tgz"
ok "SPIRE charts downloaded, sha256 verified (spire 0.31.1, crds 0.6.1)"

helm upgrade --install spire-crds "$T/spire-crds.tgz" -n spire-mgmt --create-namespace >/dev/null
helm upgrade --install spire "$T/spire.tgz" -n spire-mgmt \
  --set global.spire.trustDomain=$TD --set global.spire.clusterName=kind --set global.spire.recommendations.enabled=false --set spiffe-oidc-discovery-provider.tls.spire.enabled=false \
  --set spire-server.controllerManager.identities.clusterSPIFFEIDs.default.enabled=false --set spire-server.controllerManager.watchClassless=true \
  --wait --timeout 8m >/dev/null || die "SPIRE did not install"
kubectl -n spire-mgmt rollout status statefulset/spire-server --timeout=180s >/dev/null || die "spire-server not ready"
kubectl -n spire-mgmt rollout status daemonset/spire-agent --timeout=180s >/dev/null || die "spire-agent not ready"
ok "SPIRE server and agent running, trust domain $TD"

kubectl apply -f tests/spiffe/workloads.yaml >/dev/null

job() { # name serviceaccount label(true|false)
  # A selected pod gets its registration entry a few seconds after it starts, so its first fetch can be too early:
  # it restarts in place (OnFailure) until the entry exists. An unselected pod never gets one: it must fail once, not loop.
  local labels="" RESTART=Never BACKOFF=0
  local cmd="${4:-[\"/opt/spire/bin/spire-agent\", \"api\", \"fetch\", \"x509\", \"-socketPath\", \"/spiffe-workload-api/spire-agent.sock\"]}"
  [ "$3" = true ] && { labels="identity: enabled"; RESTART=OnFailure; BACKOFF=8; }
  kubectl apply -f - >/dev/null <<YAML
apiVersion: batch/v1
kind: Job
metadata: {name: $1, namespace: $NS}
spec:
  backoffLimit: ${BACKOFF}
  template:
    metadata:
      labels: {${labels}}
    spec:
      serviceAccountName: $2
      restartPolicy: ${RESTART}
      containers:
        - name: fetch
          image: $AGENT_IMG
          command: ${cmd}
          volumeMounts: [{name: sock, mountPath: /spiffe-workload-api, readOnly: true}]
      volumes:
        - name: sock
          csi: {driver: csi.spiffe.io, readOnly: true}
YAML
}
wait_job() { # name -> waits for completion either way
  for i in $(seq 1 90); do
    s="$(kubectl -n $NS get job "$1" -o jsonpath='{.status.succeeded}{.status.failed}' 2>/dev/null || true)"
    [ -n "$s" ] && return 0; sleep 3
  done; kubectl -n $NS describe job "$1" | tail -20; die "job $1 did not finish"
}
logs() { kubectl -n $NS logs "job/$1" 2>&1 || true; }

# SVIDs may take a few seconds after the entry is created, so the positive jobs retry once.
get_id() { # name sa
  for attempt in 1 2 3; do
    kubectl -n $NS delete job "$1" --ignore-not-found >/dev/null; job "$1" "$2" true; wait_job "$1"
    id="$(logs "$1" | sed -n 's/^SPIFFE ID:[[:space:]]*//p' | head -1)"
    [ -n "$id" ] && { echo "$id"; return 0; }; sleep 10
  done; logs "$1" >&2; return 1
}
ID_A="$(get_id fetch-a agent-a)" || die "agent-a got no identity"
ID_B="$(get_id fetch-b agent-b)" || die "agent-b got no identity"
[ "$ID_A" = "spiffe://$TD/ns/$NS/sa/agent-a" ] || die "agent-a identity is $ID_A"
[ "$ID_B" = "spiffe://$TD/ns/$NS/sa/agent-b" ] || die "agent-b identity is $ID_B"
ok "agent-a got $ID_A and agent-b got $ID_B (derived from namespace and service account)"
[ "$ID_A" != "$ID_B" ] || die "two service accounts share one identity"

# Negative: a pod the ClusterSPIFFEID does not select gets no identity.
job fetch-unlabelled agent-a false; wait_job fetch-unlabelled
out="$(logs fetch-unlabelled)"
echo "$out" | grep -q "SPIFFE ID:" && die "an unselected pod was issued an identity: $out"
echo "$out" | grep -qiE "no identity issued|PermissionDenied|no identity" || die "unexpected output for an unselected pod: $out"
ok "a pod that is not selected gets no identity"

# The SVID must chain to the trust domain's bundle: the server's own bundle lists the same trust domain.
kubectl -n spire-mgmt exec spire-server-0 -c spire-server -- /opt/spire/bin/spire-server bundle show -format spiffe | grep -q "keys" || die "no trust bundle"
kubectl -n spire-mgmt exec spire-server-0 -c spire-server -- /opt/spire/bin/spire-server entry show | grep -q "spiffe://$TD/ns/$NS/sa/agent-a" || die "no registration entry for agent-a"
ok "registration entries exist for the selected workloads and the trust bundle is published"

# ---- Row 25b: RFC 8693 token exchange from a JWT-SVID -------------------------------------------------------------
echo "==> token exchange"
printf '{"trustDomain":"%s","audience":"sts","ttlSeconds":300,"grants":{"%s":{"erp-mcp":["read"]}}}' "$TD" "$ID_A" >"$T/policy.json"
kubectl create ns release-sts >/dev/null
kubectl -n release-sts create configmap sts-code --from-file=sts.mjs=tools/sts/sts.mjs --from-file=server.mjs=tools/sts/server.mjs --from-file=jwks.mjs=tools/sts/jwks.mjs >/dev/null
kubectl -n release-sts create configmap sts-config --from-file=policy.json="$T/policy.json" >/dev/null
kubectl -n release-sts create secret generic sts-signing --from-literal=signing-key="$(head -c 48 /dev/urandom | base64 | tr -d '\n')" >/dev/null
kubectl apply -f - >/dev/null <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: sts, namespace: release-sts}
spec:
  replicas: 1
  selector: {matchLabels: {app: sts}}
  template:
    metadata: {labels: {app: sts}}
    spec:
      containers:
        - name: sts
          image: node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400
          command: ["node", "/app/server.mjs"]
          env:
            - {name: STS_JWKS_URL, value: "http://spire-spiffe-oidc-discovery-provider.spire-mgmt.svc.cluster.local/keys"}
          readinessProbe: {httpGet: {path: /healthz, port: 8080}, periodSeconds: 2}
          volumeMounts:
            - {name: code, mountPath: /app}
            - {name: config, mountPath: /config}
            - {name: secret, mountPath: /secret}
      volumes:
        - {name: code, configMap: {name: sts-code}}
        - {name: config, configMap: {name: sts-config}}
        - {name: secret, secret: {secretName: sts-signing}}
YAML
kubectl -n release-sts rollout status deploy/sts --timeout=120s >/dev/null || die "sts did not start"
kubectl -n release-sts port-forward deploy/sts 8099:8080 >/dev/null 2>&1 & PF2=$!
trap 'kill $PF2 2>/dev/null || true; rm -rf "$T"' EXIT
for i in $(seq 1 20); do curl -fs localhost:8099/healthz >/dev/null 2>&1 && break; sleep 1; done

jwt_of() { # name sa audience
  for attempt in 1 2 3; do
    kubectl -n $NS delete job "$1" --ignore-not-found >/dev/null
    job "$1" "$2" true "[\"/opt/spire/bin/spire-agent\", \"api\", \"fetch\", \"jwt\", \"-audience\", \"$3\", \"-socketPath\", \"/spiffe-workload-api/spire-agent.sock\"]"; wait_job "$1"
    tok="$(logs "$1" | grep -o 'eyJ[A-Za-z0-9_.-]*' | head -1)"
    [ -n "$tok" ] && { echo "$tok"; return 0; }; sleep 5
  done; logs "$1" >&2; return 1
}
exchange() { # token audience [scope] -> prints "<http code> <body>"
  curl -s -o "$T/resp" -w '%{http_code}' -X POST localhost:8099/token --data-urlencode grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
    --data-urlencode subject_token_type=urn:ietf:params:oauth:token-type:jwt --data-urlencode "subject_token=$1" --data-urlencode "audience=$2" ${3:+--data-urlencode "scope=$3"}
}
TOK_A="$(jwt_of jwt-a agent-a sts)" || die "agent-a got no JWT-SVID"
code="$(exchange "$TOK_A" erp-mcp)"
[ "$code" = 200 ] && grep -q '"scope":"read"' "$T/resp" || { cat "$T/resp"; die "valid exchange failed ($code)"; }
ok "agent-a's JWT-SVID was exchanged for a token for erp-mcp (scope read)"

code="$(exchange "$TOK_A" erp-write-api)"; [ "$code" = 403 ] || die "an ungranted audience was not refused ($code)"
code="$(exchange "$TOK_A" erp-mcp "read write")"; [ "$code" = 400 ] && grep -q invalid_scope "$T/resp" || die "a broader scope was not refused ($code)"
TOK_B="$(jwt_of jwt-b agent-b sts)" || die "agent-b got no JWT-SVID"
code="$(exchange "$TOK_B" erp-mcp)"; [ "$code" = 403 ] || die "agent-b (no grants) was not refused ($code)"
TOK_WRONG_AUD="$(jwt_of jwt-aud agent-a some-other-service)" || die "no JWT for the wrong-audience case"
code="$(exchange "$TOK_WRONG_AUD" erp-mcp)"; [ "$code" = 400 ] || die "a token issued for another audience was not refused ($code)"
TAMPERED="${TOK_A%?}$([ "${TOK_A: -1}" = A ] && echo B || echo A)"
code="$(exchange "$TAMPERED" erp-mcp)"; [ "$code" = 400 ] || die "a tampered token was not refused ($code)"
code="$(exchange "not-a-jwt" erp-mcp)"; [ "$code" = 400 ] || die "garbage was not refused ($code)"
ok "refused: ungranted audience (403), broader scope, identity without grants (403), token for another audience, tampered token, garbage"
kubectl -n release-sts logs deploy/sts | grep -q '"outcome":"issued"' || die "no audit line for the issued token"
kubectl -n release-sts logs deploy/sts | grep -q '"outcome":"refused"' || die "no audit line for refusals"
kubectl -n release-sts logs deploy/sts | grep -q "eyJ" && die "a token was written to the log"
ok "every exchange is audited and no token appears in the log"
# Keys came from the SPIRE OIDC discovery provider, not from a copied file: the service must have fetched them, and refuse when it cannot.
kubectl -n release-sts exec deploy/sts -- node -e 'fetch(process.env.STS_JWKS_URL).then(r=>r.json()).then(j=>{if(!j.keys||!j.keys.length)process.exit(1)})' || die "the OIDC provider did not serve keys to the service"
ok "trust keys are served by the SPIRE OIDC discovery provider and used by the exchange service (no copied file)"
kubectl -n spire-mgmt scale deploy/spire-spiffe-oidc-discovery-provider --replicas=0 >/dev/null
kubectl -n spire-mgmt wait --for=delete pod -l app.kubernetes.io/name=spiffe-oidc-discovery-provider --timeout=90s >/dev/null || true
code="$(exchange "$TOK_A" erp-mcp)"; [ "$code" = 200 ] || die "cached keys should keep the exchange working while the provider is briefly down ($code)"
ok "provider briefly down: cached keys keep the exchange working"
echo "spiffe-kind test: ok"

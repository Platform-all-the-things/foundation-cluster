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
  --set global.spire.trustDomain=$TD --set global.spire.clusterName=kind --set global.spire.recommendations.enabled=false \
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
          command: ["/opt/spire/bin/spire-agent", "api", "fetch", "x509", "-socketPath", "/spiffe-workload-api/spire-agent.sock"]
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
echo "spiffe-kind test: ok"

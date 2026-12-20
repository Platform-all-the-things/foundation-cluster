#!/usr/bin/env bash
# Default-deny NetworkPolicy baseline on a live cluster (kind with a policy-enforcing CNI).
# 1 control: without the baseline, client reaches server
# 2 with the baseline: client and other pod are denied, DNS still resolves
# 3 with an allow rule: client reaches server; the other pod is still denied
set -euo pipefail
cd "$(dirname "$0")/.."
NS=netpol-test
IMG="docker.io/nginxinc/nginx-unprivileged:1.29-alpine@sha256:0c79d56aee561a1d81c63f00eee5fb5fe29279560cdc55e91425133104c7fbe6"
CHART=charts/network-baseline
cleanup() { kubectl delete ns "$NS" --ignore-not-found --wait=false >/dev/null 2>&1 || true; }
trap cleanup EXIT
pass() { echo "ok   $*"; }
die() { echo "FAIL $*"; kubectl get netpol,pods -n "$NS" -o wide || true; exit 1; }
reach() { kubectl exec -n "$NS" "$1" -- wget -q -T 4 -O /dev/null "http://web.$NS.svc.cluster.local:8080/" >/dev/null 2>&1; }

kubectl create ns "$NS"
kubectl apply -n "$NS" -f - <<EOF
apiVersion: v1
kind: Pod
metadata: {name: web, labels: {app: web}}
spec:
  containers: [{name: web, image: "$IMG", ports: [{containerPort: 8080}]}]
---
apiVersion: v1
kind: Service
metadata: {name: web}
spec: {selector: {app: web}, ports: [{port: 8080, targetPort: 8080}]}
---
apiVersion: v1
kind: Pod
metadata: {name: cli, labels: {app: cli}}
spec:
  containers: [{name: c, image: "$IMG", command: ["sleep", "3600"]}]
---
apiVersion: v1
kind: Pod
metadata: {name: other, labels: {app: other}}
spec:
  containers: [{name: c, image: "$IMG", command: ["sleep", "3600"]}]
EOF
kubectl wait -n "$NS" --for=condition=Ready pod/web pod/cli pod/other --timeout=180s

reach cli || die "control: client cannot reach server before any policy"
pass "control: client reaches server with no policy"

helm install netbase "$CHART" -n "$NS" --set global.environment=local --set defaultDeny.ingress=true --set defaultDeny.egress=true
sleep 10
reach cli && die "client reached server under default deny"
pass "default deny: client refused"
reach other && die "other pod reached server under default deny"
pass "default deny: other pod refused"
kubectl exec -n "$NS" cli -- nslookup "web.$NS.svc.cluster.local" >/dev/null 2>&1 || die "DNS egress broken by the baseline"
pass "DNS still resolves under default deny"

helm upgrade netbase "$CHART" -n "$NS" --set global.environment=local --set defaultDeny.ingress=true --set defaultDeny.egress=true \
  --set 'allows[0].name=web' --set 'allows[0].server.app=web' --set 'allows[0].client.app=cli' --set 'allows[0].port=8080'
sleep 10
reach cli || die "allowed client cannot reach server"
pass "allow rule: client reaches server"
reach other && die "other pod reached server despite allow rule for another client"
pass "allow rule is specific: other pod still refused"
echo "network-baseline kind test: ok"

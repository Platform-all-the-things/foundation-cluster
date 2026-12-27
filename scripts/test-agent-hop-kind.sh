#!/usr/bin/env bash
# The whole recommend path on kind: Hold Desk backend (image built from the backend checkout) -> agent bridge ->
# kagent agent -> stub model, with a fake ERP behind the backend. Proves the backend returns the agent's recommendation
# for a hold, that the model saw the bridge's prompt, that a recommendation never releases the hold in the ERP,
# and that when the model is gone the backend does not invent a recommendation.
# Env: BACKEND_DIR (backend checkout), DEPLOY_DIR (deploy repo checkout, for the bridge script).
set -euo pipefail
cd "$(dirname "$0")/.."
NS=tooling-agents
BACKEND_DIR="${BACKEND_DIR:?}"; DEPLOY_DIR="${DEPLOY_DIR:?}"
PIDS=(); trap 'for p in "${PIDS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null || true; done' EXIT
ok()  { echo "ok   $1"; }
die() { echo "FAIL $1"; kubectl -n "$NS" get pods -o wide || true; for d in hold-desk-backend agent-bridge fake-erp; do kubectl -n "$NS" logs deploy/$d --tail=30 2>&1 | sed "s/^/$d: /" || true; done; exit 1; }

scripts/test-agent-workflow-kind.sh >/dev/null || { echo "FAIL the agent workflow it builds on did not pass"; exit 1; }
ok "agent layer, stub model and agent are up (agent workflow test passed)"

# Registry the nodes can pull from, then the backend image from the checkout.
docker run -d --restart=always -p 127.0.0.1:5001:5000 --network bridge --name kind-registry registry:2 >/dev/null
docker network connect kind kind-registry
for node in $(kind get nodes --name "${KIND_CLUSTER:-agent-workflow}"); do
  docker exec "$node" mkdir -p /etc/containerd/certs.d/localhost:5001
  printf '[host."http://kind-registry:5000"]\n' | docker exec -i "$node" tee /etc/containerd/certs.d/localhost:5001/hosts.toml >/dev/null
done
for i in $(seq 1 20); do curl -fs http://localhost:5001/v2/ >/dev/null && break; sleep 1; done
docker build -q -t localhost:5001/hold-desk-backend:ci "$BACKEND_DIR" >/dev/null
docker push -q localhost:5001/hold-desk-backend:ci >/dev/null
DIGEST="$(docker inspect --format '{{index .RepoDigests 0}}' localhost:5001/hold-desk-backend:ci | sed 's/.*@//')"
ok "backend image built from the checkout: $DIGEST"

kubectl -n "$NS" create configmap fake-erp-code --from-file=fake-erp.mjs=tests/agent-workflow/fake-erp.mjs
kubectl -n "$NS" create configmap agent-bridge-code --from-file=bridge.mjs="$DEPLOY_DIR/charts/agent-bridge/files/bridge.mjs"
sed "s#@BACKEND_IMAGE@#localhost:5001/hold-desk-backend:ci@$DIGEST#" tests/agent-workflow/hop.yaml | kubectl apply -f - >/dev/null
for d in fake-erp agent-bridge hold-desk-backend; do kubectl -n "$NS" rollout status deploy/$d --timeout=240s >/dev/null || die "$d did not start"; done
ok "fake ERP, agent bridge and backend are running"

kubectl -n "$NS" port-forward svc/hold-desk-backend 18080:80 >/dev/null 2>&1 & PIDS+=($!)
kubectl -n "$NS" port-forward svc/fake-erp 18081:80 >/dev/null 2>&1 & PIDS+=($!)
for i in $(seq 1 30); do curl -fs http://localhost:18080/healthz >/dev/null && curl -fs http://localhost:18081/_stats >/dev/null && break; sleep 1; done

recommend() { curl -s -m 120 -X POST http://localhost:18080/api/holds/H-2/recommend; }
out=""
for i in 1 2 3 4 5 6; do out="$(recommend)"; echo "$out" | grep -q '"recommendation":"keep_hold"' && break; sleep 10; done
echo "$out" | grep -q '"recommendation":"keep_hold"' || { echo "$out" | head -c 600; die "the backend did not return the agent's recommendation"; }
echo "$out" | grep -q "stub model" || die "the rationale did not come from the model: $out"
ok "backend returned the recommendation that travelled bridge -> kagent -> model"

seen="$(kubectl -n "$NS" logs deploy/stub-llm | grep '"seen":true' | tail -3)"
echo "$seen" | grep -q "Review hold H-2 at stage credit" || die "the model did not receive the bridge's prompt: $seen"
ok "the model received the bridge's prompt for H-2"

stats="$(curl -s http://localhost:18081/_stats)"
echo "$stats" | grep -q '"releases":0' || die "a recommendation released the hold: $stats"
echo "$stats" | grep -q '"notes":1' || die "the recommendation note was not written to the ERP: $stats"
ok "no release in the ERP, recommendation noted"

# Negative: the model is gone. The backend must not invent a recommendation, and still must not release.
kubectl -n "$NS" scale deploy/stub-llm --replicas=0 >/dev/null
# Node as PID 1 ignores SIGTERM, so the old pod lingers until its grace period ends and open connections to it keep working.
kubectl -n "$NS" wait --for=delete pod -l app=stub-llm --timeout=120s >/dev/null || die "the stub model pod did not go away"
code="$(curl -s -m 120 -o /tmp/hop-bad.json -w '%{http_code}' -X POST 'http://localhost:18080/api/holds/H-2/recommend?refresh=true')"
if [ "$code" = 200 ] && grep -q '"recommendation":"keep_hold"' /tmp/hop-bad.json; then die "backend returned a recommendation with the model down"; fi
ok "model down: no invented recommendation (HTTP $code)"
curl -s http://localhost:18081/_stats | grep -q '"releases":0' || die "the hold was released while the model was down"
ok "still no release"
echo "agent-hop-kind test: ok"

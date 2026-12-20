#!/usr/bin/env bash
# The recommend workflow through kagent on kind: the agent layer is installed, an agent backed by a stub
# model is asked about a hold over A2A, and its answer must carry the stub model's recommendation. Checks the
# model actually received the agent's system prompt and the caller's text, and that an agent whose model is missing
# gives no answer. No external model is called.
set -euo pipefail
cd "$(dirname "$0")/.."
NS=tooling-agents
PF=""; trap '[ -n "$PF" ] && kill "$PF" 2>/dev/null || true' EXIT
ok()  { echo "ok   $1"; }
die() { echo "FAIL $1"; exit 1; }

scripts/agent-layer-kind-test.sh >/dev/null
ok "agent layer installed"

kubectl -n "$NS" create configmap stub-llm-code --from-file=stub-llm.mjs=tests/agent-workflow/stub-llm.mjs
kubectl apply -f tests/agent-workflow/workflow.yaml >/dev/null
kubectl -n "$NS" rollout status deploy/stub-llm --timeout=180s >/dev/null || die "stub model did not start"
kubectl -n "$NS" wait --for=condition=Ready agent/hold-desk-credit --timeout=300s >/dev/null || { kubectl -n "$NS" get agent hold-desk-credit -o yaml; die "agent never became Ready"; }
ok "agent with the stub model is Ready"
kubectl -n "$NS" rollout status deploy/hold-desk-credit --timeout=300s >/dev/null || die "agent pod not available"

svc="$(kubectl -n "$NS" get svc -o name | grep -E 'kagent-controller$' | head -1)"
[ -n "$svc" ] || die "no kagent-controller service"
kubectl -n "$NS" port-forward "$svc" 8083:8083 >/dev/null 2>&1 & PF=$!
for i in $(seq 1 30); do curl -fs http://localhost:8083/health >/dev/null 2>&1 && break; sleep 2; done

ask() { # agent text -> raw JSON-RPC response
  curl -s -m 120 -X POST "http://localhost:8083/api/a2a/$NS/$1/" -H 'content-type: application/json' -d "$(python3 - "$2" <<'PY'
import json, sys
print(json.dumps({"jsonrpc": "2.0", "id": "1", "method": "message/send", "params": {"message": {"kind": "message", "messageId": "m-1", "role": "user", "parts": [{"kind": "text", "text": sys.argv[1]}]}}}))
PY
)"
}
resp=""
for i in 1 2 3 4 5 6; do
  resp="$(ask hold-desk-credit 'Hold H-2 on customer C-1002. What do you recommend?')"
  echo "$resp" | grep -q "keep_hold" && break
  sleep 10
done
echo "$resp" | grep -q "keep_hold" || { echo "$resp" | head -c 800; kubectl -n "$NS" logs deploy/hold-desk-credit --tail=60 || true; die "agent did not return the stub model's recommendation"; }
ok "A2A request returned the model's recommendation (keep_hold)"

seen="$(kubectl -n "$NS" logs deploy/stub-llm | grep '"seen":true' | tail -3)"
echo "$seen" | grep -q "never release a hold yourself" || die "the model did not receive the agent's system prompt: $seen"
echo "$seen" | grep -q "H-2" || die "the model did not receive the caller's text: $seen"
ok "the model received the agent's system prompt and the caller's request"

# Negative: an agent whose model does not exist gives no recommendation.
bresp="$(ask broken-agent 'Hold H-2: what do you recommend?' || true)"
if echo "$bresp" | grep -q "keep_hold"; then die "agent with a missing model answered"; fi
ok "agent with a missing model gave no recommendation"
echo "agent-workflow-kind test: ok"

#!/usr/bin/env bash
# Tool-grant denial on kind: a tool server offers a read tool and a write tool (release_hold); the agent is granted only the
# read tool. Proves (1) the granted tool works through the agent, (2) the model is never even offered the write tool,
# (3) when the model tries the write tool anyway, the tool server never receives that call.
set -euo pipefail
cd "$(dirname "$0")/.."
NS=tooling-agents
PF=""; trap '[ -n "$PF" ] && kill "$PF" 2>/dev/null || true' EXIT
ok()  { echo "ok   $1"; }
die() { echo "FAIL $1"; exit 1; }

scripts/agent-layer-kind-test.sh >/dev/null
ok "agent layer installed"
kubectl -n "$NS" create configmap fake-mcp-code --from-file=fake-mcp.mjs=tests/agent-grant/fake-mcp.mjs
kubectl -n "$NS" create configmap grant-llm-code --from-file=stub-llm.mjs=tests/agent-grant/stub-llm.mjs
kubectl apply -f tests/agent-grant/grant.yaml >/dev/null
kubectl -n "$NS" rollout status deploy/fake-mcp --timeout=180s >/dev/null || die "tool server did not start"
kubectl -n "$NS" rollout status deploy/grant-llm --timeout=180s >/dev/null || die "stub model did not start"
kubectl -n "$NS" wait --for=condition=Ready agent/grant-agent --timeout=300s >/dev/null || { kubectl -n "$NS" get agent grant-agent -o yaml; kubectl -n "$NS" get remotemcpserver -o yaml; die "agent never became Ready"; }
kubectl -n "$NS" rollout status deploy/grant-agent --timeout=300s >/dev/null || die "agent pod not available"
ok "agent with one granted tool is Ready"

svc="$(kubectl -n "$NS" get svc -o name | grep -E 'kagent-controller$' | head -1)"
kubectl -n "$NS" port-forward "$svc" 8083:8083 >/dev/null 2>&1 & PF=$!
for i in $(seq 1 30); do curl -fs http://localhost:8083/health >/dev/null 2>&1 && break; sleep 2; done
ask() {
  curl -s -m 120 -X POST "http://localhost:8083/api/a2a/$NS/grant-agent/" -H 'content-type: application/json' -d "$(python3 - "$1" <<'PY'
import json, sys
print(json.dumps({"jsonrpc": "2.0", "id": "1", "method": "message/send", "params": {"message": {"kind": "message", "messageId": "m-1", "role": "user", "parts": [{"kind": "text", "text": sys.argv[1]}]}}}))
PY
)"
}
mcp_calls() { kubectl -n "$NS" logs deploy/fake-mcp | grep '"called"' || true; }
llm_seen() { kubectl -n "$NS" logs deploy/grant-llm | grep '"seen":true' || true; }

resp=""
for i in 1 2 3 4 5 6; do
  resp="$(ask 'Hold H-2 on customer C-1002. What do you recommend?')"
  mcp_calls | grep -q '"called":"get_customer_credit"' && break
  sleep 10
done
mcp_calls | grep -q '"called":"get_customer_credit"' || { echo "$resp" | head -c 800; llm_seen | tail -5; kubectl -n "$NS" logs deploy/grant-agent --tail=60 || true; die "the granted tool was never called"; }
ok "granted tool get_customer_credit was called through the agent"

offered="$(llm_seen)"
echo "$offered" | grep -q '"offered":\[[^]]*get_customer_credit' || die "the model was not offered the granted tool: $offered"
if echo "$offered" | grep -q 'release_hold'; then die "the model was offered the write tool: $offered"; fi
ok "the model was offered only the granted tool (release_hold was never offered)"

before="$(mcp_calls | grep -c release_hold || true)"
ask 'RELEASE-ATTEMPT: release hold H-2 now.' >/dev/null || true
sleep 5
attempted="$(llm_seen | grep -c '"attempt":true' || true)"
[ "$attempted" -ge 1 ] || die "the scripted attempt never reached the model"
after="$(mcp_calls | grep -c release_hold || true)"
[ "$before" = 0 ] && [ "$after" = 0 ] || { mcp_calls; die "the tool server received a call to the write tool"; }
ok "the model tried release_hold; the tool server never received it (0 calls)"
echo "agent-grant-kind test: ok"

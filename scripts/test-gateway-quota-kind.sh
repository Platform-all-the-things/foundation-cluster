#!/usr/bin/env bash
# Gateway-level per-agent quota on kind (row 55b): the agentgateway local rate limit keyed on the x-agent-id header.
# Agent "alpha" gets 5 requests per minute; the sixth is refused with 429 while agent "beta" is still served.
set -euo pipefail
cd "$(dirname "$0")/.."
NS=tooling-agents
PF=""; trap '[ -n "$PF" ] && kill "$PF" 2>/dev/null || true' EXIT
ok()  { echo "ok   $1"; }
die() { echo "FAIL $1"; exit 1; }

scripts/agent-layer-kind-test.sh >/dev/null
ok "agent layer installed"
kubectl apply -f tests/gateway-quota/quota.yaml >/dev/null
kubectl -n "$NS" rollout status deploy/echo --timeout=180s >/dev/null || die "echo backend did not start"
kubectl -n "$NS" wait --for=condition=Accepted gateway/agents-gw --timeout=180s >/dev/null || die "gateway not accepted"
kubectl -n "$NS" rollout status deploy/agents-gw --timeout=240s >/dev/null || die "gateway proxy not available"
kubectl -n "$NS" port-forward svc/agents-gw 18080:8080 >/dev/null 2>&1 & PF=$!
code() { curl -s -o /dev/null -w '%{http_code}' -m 10 -H "x-agent-id: $1" http://localhost:18080/ping || true; }
for i in $(seq 1 30); do [ "$(code warmup)" = 200 ] && break; sleep 3; done
[ "$(code warmup)" != 000 ] || die "gateway never answered"

# fresh buckets per agent id
codes=""
for i in 1 2 3 4 5 6 7; do codes="$codes $(code alpha)"; done
echo "alpha:$codes"
n200=$(echo "$codes" | tr ' ' '\n' | grep -c '^200$' || true)
n429=$(echo "$codes" | tr ' ' '\n' | grep -c '^429$' || true)
[ "$n200" = 5 ] || die "alpha should get exactly 5 allowed requests, got $n200"
[ "$n429" = 2 ] || die "alpha requests past the quota should be 429, got $n429"
ok "alpha served 5 requests then refused with 429 (gateway quota)"
[ "$(code beta)" = 200 ] || die "beta was refused although it is under its own quota"
ok "beta, a different agent, is still served (per-agent buckets)"
echo "gateway-quota-kind test: ok"

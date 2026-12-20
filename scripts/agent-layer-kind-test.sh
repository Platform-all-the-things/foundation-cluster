#!/usr/bin/env bash
# Installs the agent layer for the local tier on the current kind context and checks it works:
# shared Postgres passes its helm test, kagent (0.10.x) and agentgateway are Available, a declarative
# agent becomes Ready, and an agent with a missing model is refused. No model is called.
set -euo pipefail
cd "$(dirname "$0")/.."
export ENVIRONMENT=local PROVIDER=local
NS=tooling-agents
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

helm upgrade --install cloud-adapter charts/cloud-adapter -n kube-system -f adapters/local/values.yaml --wait >/dev/null
kubectl get ns "$NS" >/dev/null
kubectl -n "$NS" create secret generic kagent-openai --from-literal=OPENAI_API_KEY=dummy-not-a-real-key --dry-run=client -o yaml | kubectl apply -f - >/dev/null

scripts/agent-layer.sh install

helm test shared-postgres -n "$NS" >/dev/null && ok "shared-postgres helm test" || bad "shared-postgres helm test"
for d in $(kubectl -n "$NS" get deploy -o name); do
  kubectl -n "$NS" rollout status "$d" --timeout=300s >/dev/null && ok "$d available" || bad "$d not available"
done
kubectl -n foundation-agentgateway rollout status deploy --timeout=300s >/dev/null && ok "agentgateway available" || bad "agentgateway not available"

kubectl apply -f tests/agent-layer/agent.yaml >/dev/null
if kubectl -n "$NS" wait --for=condition=Ready agent/test-agent --timeout=300s >/dev/null; then ok "declarative agent becomes Ready"; else bad "declarative agent never became Ready"; kubectl -n "$NS" get agent test-agent -o yaml || true; fi

# Negative: an agent pointing at a missing model must not become Ready.
kubectl apply -f tests/agent-layer/agent-missing-model.yaml >/dev/null
sleep 20
ready="$(kubectl -n "$NS" get agent broken-agent -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
if [ "$ready" = "True" ]; then bad "agent with a missing model reported Ready"; else ok "agent with a missing model is not Ready (status: ${ready:-none})"; fi

echo "agent-layer-kind-test: $([ $fail = 0 ] && echo ok || echo FAIL)"
exit $fail

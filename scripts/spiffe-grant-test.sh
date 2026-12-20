#!/usr/bin/env bash
# Tool-grant denial test with plain test pods (no kagent), per spikes/d15-agent-suite/NOTES.md "Recommended path" step 1.
# Needs a cluster with the agent layer and SPIFFE installed: SPIFFE=1 scripts/agent-layer.sh install
# Proves: a caller whose SPIFFE ID is granted a tool can call it; the same caller calling another tool is denied;
# a caller with a different SPIFFE ID is denied; a caller with no SVID is denied. STATUS: built, not run on a cluster.
# The server certificate carries only a SPIFFE URI SAN, which curl cannot match to a DNS name, so server
# verification is skipped (-k): this test checks who may call a tool, not gateway authentication.
set -uo pipefail
cd "$(dirname "$0")/.."
T=releases/agent-layer/tests/spiffe-grant
NS=tooling-agents
GW="https://agents-gw-spiffe.$NS.svc:443/"
fail=0
k() { kubectl -n "$NS" "$@"; }

k apply -f "$T/tool-server.yaml" -f "$T/identities.yaml" -f "$T/gateway.yaml" -f "$T/clients.yaml"
k rollout status deploy/demo-tools --timeout=180s
k wait --for=condition=Ready pod/client-summarizer pod/client-intruder --timeout=240s
# SVIDs are written asynchronously by spiffe-helper.
for p in client-summarizer client-intruder; do
  for _ in $(seq 1 30); do k exec "$p" -c curl -- test -s /certs/svid.pem 2>/dev/null && break; sleep 2; done
done

# mcp <pod> <with-cert yes|no> <json-rpc body>; prints the response body. Opens a session first (initialize).
mcp() {
  local pod="$1" cert="$2" body="$3" certargs=""
  [ "$cert" = yes ] && certargs="--cert /certs/svid.pem --key /certs/svid_key.pem"
  k exec "$pod" -c curl -- sh -c "
    h=\$(mktemp)
    curl -sk -m 15 -D \"\$h\" -o /dev/null $certargs -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' \
      -d '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{},\"clientInfo\":{\"name\":\"grant-test\",\"version\":\"0\"}}}' $GW
    sid=\$(grep -i '^mcp-session-id:' \"\$h\" | tr -d '\r' | cut -d' ' -f2)
    curl -sk -m 15 $certargs -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' \${sid:+-H \"mcp-session-id: \$sid\"} \
      -d '$body' $GW" 2>&1
}
call() { printf '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"%s","arguments":{}}}' "$1"; }
LIST='{"jsonrpc":"2.0","id":2,"method":"tools/list"}'

check() { # name expectation(allow|deny) output marker
  local name="$1" want="$2" out="$3" marker="$4"
  if [ "$want" = allow ] && printf '%s' "$out" | grep -q "$marker"; then echo "ok   $name (allowed)"
  elif [ "$want" = deny ] && ! printf '%s' "$out" | grep -q "$marker"; then echo "ok   $name (denied)"
  else echo "FAIL $name: expected $want"; printf '%s\n' "$out" | head -5; fail=1; fi
}

out="$(mcp client-summarizer yes "$LIST")"
check "summarizer lists fetch"            allow "$out" '"name":"fetch"'
check "summarizer does not see delete"    deny  "$out" '"name":"delete"'
check "summarizer calls fetch"            allow "$(mcp client-summarizer yes "$(call fetch)")" 'fetch ok'
check "summarizer calls delete"           deny  "$(mcp client-summarizer yes "$(call delete)")" 'delete ok'
check "intruder calls fetch"              deny  "$(mcp client-intruder yes "$(call fetch)")" 'fetch ok'
check "caller without an SVID calls fetch" deny "$(mcp client-summarizer no "$(call fetch)")" 'fetch ok'

echo "spiffe-grant-test: $([ $fail = 0 ] && echo ok || echo FAIL)"
exit $fail

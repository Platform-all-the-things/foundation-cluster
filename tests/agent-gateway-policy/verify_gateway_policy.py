#!/usr/bin/env python3
"""Runtime verification of per-agent quotas, rate limits, and circuit breakers on kind.

Expects port-forwards to:
  --gateway-url  (e.g. http://127.0.0.1:18080 -> agentgateway Gateway Service)
  --backend-url  (e.g. http://127.0.0.1:18081 -> backend Service for /_admin/* controls)
  --host         (Gateway Host header, default agent-gateway.local.invalid)

Proves:
  1. Requests within per-agent quota and rate limit succeed (HTTP 200).
  2. Exceeding the per-agent rate limit returns HTTP 429 from agentgateway.
  3. Exhausting one agent's quota returns HTTP 429 even after the rate-limit window refills.
  4. Another agent identity is unaffected while the first agent is quota-exhausted (HTTP 200).
  5. A failing backend trips the circuit breaker (fast HTTP 503 with no backend hit) and
     recovers to HTTP 200 after the half-open/ejection interval.
"""
import argparse
import json
import sys
import time
import urllib.error
import urllib.request


def http_get(url, headers=None, timeout=5.0):
    req = urllib.request.Request(url, headers=headers or {}, method="GET")
    t0 = time.monotonic()
    try:
        # nosemgrep: python.lang.security.audit.dynamic-urllib-use-detected.dynamic-urllib-use-detected -- test helper; the URL is the in-cluster gateway address given by the test script, never user input
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            return resp.status, body, (time.monotonic() - t0) * 1000.0
    except urllib.error.HTTPError as err:
        body = err.read().decode("utf-8", errors="replace")
        return err.code, body, (time.monotonic() - t0) * 1000.0


def set_backend_mode(backend_url, state, delay_ms=500, reset=False):
    q = f"state={state}&delayMs={delay_ms}"
    if reset:
        q += "&reset=1"
    status, body, _ = http_get(f"{backend_url}/_admin/mode?{q}")
    if status != 200:
        raise RuntimeError(f"failed to set backend mode={state}: HTTP {status} {body}")
    return json.loads(body)


def get_backend_stats(backend_url):
    status, body, _ = http_get(f"{backend_url}/_admin/stats")
    if status != 200:
        raise RuntimeError(f"failed to read backend stats: HTTP {status} {body}")
    return json.loads(body)


def call_gateway(gateway_url, host, agent_id, path="/api/agent"):
    return http_get(
        f"{gateway_url}{path}",
        headers={
            "Host": host,
            "x-agent-id": agent_id,
        },
    )


def wait_for_gateway_ready(gateway_url, host, timeout_s=30):
    deadline = time.monotonic() + timeout_s
    last = None
    while time.monotonic() < deadline:
        try:
            code, body, _ = call_gateway(gateway_url, host, "agent-warmup")
            if code == 200:
                return
            last = f"HTTP {code}: {body[:120]}"
        except Exception as exc:
            last = str(exc)
        time.sleep(1.0)
    raise RuntimeError(f"gateway did not become ready within {timeout_s}s (last: {last})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gateway-url", default="http://127.0.0.1:18080")
    parser.add_argument("--backend-url", default="http://127.0.0.1:18081")
    parser.add_argument("--host", default="agent-gateway.local.invalid")
    parser.add_argument("--rate-limit", type=int, default=3)
    parser.add_argument("--quota", type=int, default=5)
    parser.add_argument("--cb-failures", type=int, default=3)
    parser.add_argument("--cb-ejection-seconds", type=float, default=5.0)
    args = parser.parse_args()

    print("==> Waiting for gateway readiness")
    set_backend_mode(args.backend_url, "healthy", delay_ms=500, reset=True)
    wait_for_gateway_ready(args.gateway_url, args.host)
    print("ok   gateway ready")

    # 1. Requests within quota and rate limit succeed.
    print("==> Test 1: Requests within per-agent quota succeed")
    for i in range(2):
        code, body, _ = call_gateway(args.gateway_url, args.host, "agent-alpha")
        if code != 200:
            raise AssertionError(f"expected HTTP 200 for agent-alpha request {i+1}, got {code}: {body}")
    print("ok   agent-alpha within-quota requests returned HTTP 200")

    # 2. Exceeding per-agent rate limit returns HTTP 429.
    print("==> Test 2: Exceeding per-agent rate limit returns HTTP 429")
    # Wait 1.2s so agent-alpha starts a fresh 1-second rate-limit window, then burst > rate_limit.
    time.sleep(1.2)
    burst_codes = []
    for _ in range(args.rate_limit + 2):
        code, _, _ = call_gateway(args.gateway_url, args.host, "agent-alpha")
        burst_codes.append(code)
    print(f"     agent-alpha burst status codes: {burst_codes}")
    if 429 not in burst_codes:
        raise AssertionError(f"expected HTTP 429 when exceeding rate limit ({args.rate_limit}/s), got {burst_codes}")
    print("ok   per-agent rate limit enforced with HTTP 429")

    # 3. Exhaust agent-alpha's hourly quota and confirm HTTP 429 persists after rate-limit refill.
    print("==> Test 3: Exhausting agent-alpha quota persists across rate-limit window refill")
    # Ensure agent-alpha has consumed all quota tokens (spacing requests > 1.1s apart).
    exhausted = False
    for attempt in range(args.quota + 2):
        time.sleep(1.2)
        code, _, _ = call_gateway(args.gateway_url, args.host, "agent-alpha")
        if code == 429:
            exhausted = True
            break
    if not exhausted:
        raise AssertionError(f"agent-alpha did not exhaust quota={args.quota} after {args.quota + 2} spaced requests")
    # Wait another 1.2s to prove it is the quota (not the 1s rate limit) blocking agent-alpha.
    time.sleep(1.2)
    code, body, _ = call_gateway(args.gateway_url, args.host, "agent-alpha")
    if code != 429:
        raise AssertionError(f"expected agent-alpha to remain HTTP 429 after quota exhaustion, got {code}: {body}")
    print("ok   agent-alpha quota exhausted (HTTP 429 persists after rate-limit refill)")

    # 4. Agent isolation: agent-bravo succeeds while agent-alpha is quota-exhausted.
    print("==> Test 4: Exhausting agent-alpha does not affect agent-bravo")
    for i in range(2):
        code, body, _ = call_gateway(args.gateway_url, args.host, "agent-bravo")
        if code != 200:
            raise AssertionError(f"expected HTTP 200 for agent-bravo request {i+1}, got {code}: {body}")
    alpha_again, _, _ = call_gateway(args.gateway_url, args.host, "agent-alpha")
    if alpha_again != 429:
        raise AssertionError(f"expected agent-alpha still HTTP 429, got {alpha_again}")
    print("ok   agent-bravo unaffected (HTTP 200) while agent-alpha remains HTTP 429")

    # 5. Circuit breaker trips on failing backend (fast 503) and recovers after half-open interval.
    print("==> Test 5: Failing backend trips circuit breaker (fast 503) then recovers after half-open interval")
    fail_delay_ms = 500
    set_backend_mode(args.backend_url, "fail", delay_ms=fail_delay_ms, reset=True)

    # Send cb_failures requests with agent-charlie (fresh quota) spaced slightly so rate-limit does not trip.
    for i in range(args.cb_failures):
        code, body, elapsed_ms = call_gateway(args.gateway_url, args.host, "agent-charlie")
        print(f"     failure probe {i+1}/{args.cb_failures}: HTTP {code} in {elapsed_ms:.1f}ms")
        if code != 500:
            raise AssertionError(f"expected HTTP 500 from failing backend probe {i+1}, got {code}: {body}")

    # Give Envoy outlier detection a brief tick to record ejection if needed.
    time.sleep(0.2)
    hits_before_open = get_backend_stats(args.backend_url)["agentHits"]

    # Next request must fail fast with HTTP 503 (circuit open) without reaching the slow backend.
    cb_code, cb_body, cb_ms = call_gateway(args.gateway_url, args.host, "agent-delta")
    hits_after_open = get_backend_stats(args.backend_url)["agentHits"]
    print(f"     circuit-open probe: HTTP {cb_code} in {cb_ms:.1f}ms (backend hits {hits_before_open} -> {hits_after_open})")
    if cb_code != 503:
        raise AssertionError(f"expected fast HTTP 503 when circuit breaker is open, got HTTP {cb_code}: {cb_body}")
    if cb_ms >= fail_delay_ms * 0.6:
        raise AssertionError(f"expected fast 503 (< {fail_delay_ms * 0.6:.0f}ms), took {cb_ms:.1f}ms")
    if hits_after_open != hits_before_open:
        raise AssertionError(
            f"expected backend not to be called while circuit is open, hits went {hits_before_open} -> {hits_after_open}"
        )
    print(f"ok   circuit breaker tripped: fast HTTP 503 in {cb_ms:.1f}ms with 0 backend hits")

    # Restore backend health and wait for the half-open / ejection interval to elapse.
    set_backend_mode(args.backend_url, "healthy", delay_ms=0, reset=False)
    wait_s = args.cb_ejection_seconds + 1.5
    print(f"     backend restored to healthy; waiting {wait_s:.1f}s for half-open recovery")
    time.sleep(wait_s)

    rec_code, rec_body, rec_ms = call_gateway(args.gateway_url, args.host, "agent-delta")
    print(f"     post-recovery probe: HTTP {rec_code} in {rec_ms:.1f}ms")
    if rec_code != 200:
        raise AssertionError(f"expected HTTP 200 after half-open recovery interval, got HTTP {rec_code}: {rec_body}")
    print("ok   circuit breaker recovered to HTTP 200 after half-open interval")

    print("verify_gateway_policy: ALL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())

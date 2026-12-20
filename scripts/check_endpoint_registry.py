#!/usr/bin/env python3
"""Canonical endpoint registry validator (capability row 5.2).

Verifies that:
  1. Every environment in config/endpoint-registry.yaml defines valid endpoints with
     owners, schemes (https required above local), and required FE/BE/MCP services.
  2. All FE, BE, and MCP consumer URLs resolve exactly against the canonical registry.
  3. Optional --chart-values file matches the canonical local endpoints and consumers.
  4. Optional --check-endpoint <id>=<url> queries resolve against the canonical registry
     and refuse unknown endpoints or mismatched URLs.
"""
import argparse
import sys
from urllib.parse import urlparse

import yaml

REQUIRED_CONSUMERS = ("frontend", "backend", "mcp")
REQUIRED_ENDPOINTS = ("hold-desk-frontend", "hold-desk-backend", "hold-desk-mcp")


def _validate_url(url, env_name, where):
    problems = []
    if not isinstance(url, str) or not url.strip():
        return [f"{where}: URL is empty"]
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        problems.append(f"{where}: invalid URL {url!r}")
    elif env_name != "local" and parsed.scheme != "https":
        problems.append(f"{where}: non-local environment {env_name!r} requires https URL, got {url!r}")
    return problems


def resolve_endpoint(endpoints, endpoint_id, url):
    """Resolve a single endpoint_id=url against the canonical endpoints mapping."""
    if endpoint_id not in endpoints:
        return [f"unknown endpoint {endpoint_id!r} is not registered in canonical endpoint registry"]
    canonical = (endpoints[endpoint_id] or {}).get("url")
    if canonical != url:
        return [
            f"endpoint {endpoint_id!r} URL mismatch: got {url!r}, canonical registry has {canonical!r}"
        ]
    return []


def validate_environment(env_name, env_cfg):
    problems = []
    if not isinstance(env_cfg, dict):
        return [f"environment {env_name!r} must be a mapping"]

    endpoints = env_cfg.get("endpoints") or {}
    if not isinstance(endpoints, dict) or not endpoints:
        return [f"environment {env_name!r} defines no endpoints"]

    for req in REQUIRED_ENDPOINTS:
        if req not in endpoints:
            problems.append(f"environment {env_name!r} missing required canonical endpoint {req!r}")

    for eid, entry in sorted(endpoints.items()):
        if not isinstance(entry, dict):
            problems.append(f"{env_name}.endpoints.{eid}: must be a mapping")
            continue
        if not entry.get("owner"):
            problems.append(f"{env_name}.endpoints.{eid}: owner is required")
        problems.extend(_validate_url(entry.get("url"), env_name, f"{env_name}.endpoints.{eid}"))

    consumers = env_cfg.get("consumers") or {}
    if not isinstance(consumers, dict):
        problems.append(f"environment {env_name!r}: consumers must be a mapping")
        return problems

    for role in REQUIRED_CONSUMERS:
        if role not in consumers:
            problems.append(f"environment {env_name!r}: missing required consumer {role!r} (FE/BE/MCP)")
            continue
        c = consumers[role] or {}
        eid = c.get("endpoint")
        url = c.get("url")
        if not eid:
            problems.append(f"{env_name}.consumers.{role}: missing endpoint key")
        else:
            problems.extend(
                f"{env_name}.consumers.{role}: {err}"
                for err in resolve_endpoint(endpoints, eid, url)
            )
        calls = c.get("calls") or {}
        if not isinstance(calls, dict):
            problems.append(f"{env_name}.consumers.{role}.calls must be a mapping")
            continue
        for target_id, target_url in sorted(calls.items()):
            problems.extend(
                f"{env_name}.consumers.{role}.calls.{target_id}: {err}"
                for err in resolve_endpoint(endpoints, target_id, target_url)
            )

    return problems


def validate_registry(registry_data, env_filter=None):
    problems = []
    if not isinstance(registry_data, dict):
        return ["endpoint registry must be a YAML mapping"]
    envs = registry_data.get("environments") or {}
    if not isinstance(envs, dict) or not envs:
        return ["endpoint registry defines no environments"]

    targets = [env_filter] if env_filter else sorted(envs.keys())
    for env_name in targets:
        if env_name not in envs:
            problems.append(f"unknown environment {env_name!r} in endpoint registry")
            continue
        problems.extend(validate_environment(env_name, envs[env_name]))
    return problems


def validate_chart_values(registry_data, chart_values_data, env_name="local"):
    problems = []
    envs = (registry_data or {}).get("environments") or {}
    if env_name not in envs:
        return [f"registry missing environment {env_name!r}"]
    canonical_eps = envs[env_name].get("endpoints") or {}
    chart_reg = (chart_values_data or {}).get("endpointRegistry") or {}
    chart_eps = chart_reg.get("endpoints") or {}
    chart_consumers = chart_reg.get("consumers") or {}

    for req in REQUIRED_ENDPOINTS:
        if req not in chart_eps:
            problems.append(f"chart values missing canonical endpoint {req!r}")
    for eid, entry in sorted(chart_eps.items()):
        problems.extend(
            f"chart endpointRegistry.endpoints.{eid}: {err}"
            for err in resolve_endpoint(canonical_eps, eid, (entry or {}).get("url"))
        )
    for role in REQUIRED_CONSUMERS:
        c = chart_consumers.get(role) or {}
        eid = c.get("endpoint")
        url = c.get("url")
        problems.extend(
            f"chart endpointRegistry.consumers.{role}: {err}"
            for err in resolve_endpoint(canonical_eps, eid, url)
        )
        for tid, turl in sorted((c.get("calls") or {}).items()):
            problems.extend(
                f"chart endpointRegistry.consumers.{role}.calls.{tid}: {err}"
                for err in resolve_endpoint(canonical_eps, tid, turl)
            )
    return problems


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--registry", default="config/endpoint-registry.yaml")
    parser.add_argument("--env", default=None, help="Check only a single environment (local/staging/production)")
    parser.add_argument("--chart-values", default=None, help="Verify Helm chart values.yaml against registry")
    parser.add_argument(
        "--check-endpoint",
        action="append",
        default=[],
        help="Verify <endpoint-id>=<url> resolves against the canonical registry (for --env, default local)",
    )
    args = parser.parse_args(argv)

    try:
        with open(args.registry, encoding="utf-8") as fh:
            reg = yaml.safe_load(fh)
    except (OSError, yaml.YAMLError) as exc:
        print(f"endpoint-registry: FAIL cannot read {args.registry}: {exc}")
        return 1

    problems = validate_registry(reg, env_filter=args.env)

    if args.chart_values:
        try:
            with open(args.chart_values, encoding="utf-8") as fh:
                cvals = yaml.safe_load(fh)
        except (OSError, yaml.YAMLError) as exc:
            print(f"endpoint-registry: FAIL cannot read {args.chart_values}: {exc}")
            return 1
        problems.extend(validate_chart_values(reg, cvals, env_name=args.env or "local"))

    if args.check_endpoint:
        env_key = args.env or "local"
        endpoints = ((reg.get("environments") or {}).get(env_key) or {}).get("endpoints") or {}
        for spec in args.check_endpoint:
            if "=" not in spec:
                problems.append(f"--check-endpoint must be <id>=<url>, got {spec!r}")
                continue
            eid, url = spec.split("=", 1)
            problems.extend(resolve_endpoint(endpoints, eid.strip(), url.strip()))

    for p in problems:
        print(f"endpoint-registry: FAIL {p}")
    print("endpoint-registry: FAIL" if problems else "endpoint-registry: ok")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())

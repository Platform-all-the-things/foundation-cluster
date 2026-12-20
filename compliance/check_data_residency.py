#!/usr/bin/env python3
"""Data-residency region allowlist checker for the unified compliance-profile.yaml.

Reads residency.allowed_regions from the repository's compliance-profile.yaml
format (version: 1, name, residency.{enforce,allowed_regions}, availability,
keys, exceptions), validates region codes against region-catalog.json, and
verifies that adapter values, IaC stack variables, and service endpoints
resolve only to allowed regions.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

import yaml

COMPLIANCE_DIR = Path(__file__).resolve().parent
DEFAULT_CATALOG_PATH = COMPLIANCE_DIR / "region-catalog.json"

PROVIDERS = ("gke", "aks", "eks")
ALLOWED_TOP_LEVEL_KEYS = {"version", "name", "residency", "availability", "keys", "retention", "exceptions"}
REGION_CODE_RE = re.compile(r"^[a-z][a-z0-9-]{1,31}$")

# Matches region-qualified cloud and invented endpoints such as:
#   db.ap-southeast-5.rds.amazonaws.com
#   bucket.s3.eu-central-1.amazonaws.com
#   pg.malaysiawest.postgres.database.azure.com
#   kv.meridian-west.vault.example.invalid
#   svc.europe-west3.sql.goog
ENDPOINT_REGION_PATTERNS = [
    re.compile(r"\.([a-z0-9-]+)\.(?:rds|s3|kms|eks|amazonaws)\.", re.IGNORECASE),
    re.compile(r"\.s3[.-]([a-z0-9-]+)\.amazonaws\.com$", re.IGNORECASE),
    re.compile(r"\.([a-z0-9-]+)\.(?:postgres\.database\.azure\.com|vault\.azure\.net|blob\.core\.windows\.net)$", re.IGNORECASE),
    re.compile(r"\.([a-z0-9-]+)\.(?:sql\.goog|run\.app|cloudfunctions\.net)$", re.IGNORECASE),
    re.compile(r"\.([a-z0-9-]+)\.(?:vault|db|storage|api|mcp)\.example\.invalid$", re.IGNORECASE),
]

# Availability zone suffixes:
#   AWS: ap-southeast-1a -> ap-southeast-1
#   GCP: europe-west3-a -> europe-west3
AWS_AZ_RE = re.compile(r"^([a-z]{2}-[a-z]+-\d+)[a-z]$")
GCP_AZ_RE = re.compile(r"^([a-z]+-[a-z]+\d+)-[a-z]$")


def load_json(path: Path) -> dict[str, Any]:
    with path.open("r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict):
        raise ValueError(f"{path}: expected JSON object")
    return data


def load_yaml_or_json(path: Path) -> dict[str, Any]:
    with path.open("r", encoding="utf-8") as fh:
        data = yaml.safe_load(fh)
    if not isinstance(data, dict):
        raise ValueError(f"{path}: expected YAML/JSON mapping")
    return data


def load_region_catalog(catalog_path: Path = DEFAULT_CATALOG_PATH) -> dict[str, dict[str, str]]:
    raw = load_json(catalog_path)
    regions = raw.get("regions")
    if not isinstance(regions, dict) or not regions:
        raise ValueError(f"{catalog_path}: regions map must be non-empty")
    return regions


def normalize_region_or_az(value: str) -> str:
    cleaned = value.strip().lower()
    m_aws = AWS_AZ_RE.match(cleaned)
    if m_aws:
        return m_aws.group(1)
    m_gcp = GCP_AZ_RE.match(cleaned)
    if m_gcp:
        return m_gcp.group(1)
    return cleaned


def validate_profile_structure(profile: Any) -> list[str]:
    """Validate the unified compliance-profile.yaml structure (matching scripts/check_compliance.py)."""
    errors: list[str] = []
    if not isinstance(profile, dict):
        return ["profile_invalid: profile must be a YAML/JSON mapping"]

    extra_top = sorted(set(profile.keys()) - ALLOWED_TOP_LEVEL_KEYS)
    if extra_top:
        errors.append(f"profile_invalid: unexpected top-level properties {extra_top}")

    if profile.get("version") != 1:
        errors.append("profile_invalid: version must be 1")
    name = profile.get("name")
    if not isinstance(name, str) or not name.strip():
        errors.append("profile_invalid: name must be a non-empty string")

    res = profile.get("residency")
    if res is None:
        res = {}
    if not isinstance(res, dict):
        errors.append("profile_invalid: residency must be a mapping")
        return errors

    enforce = res.get("enforce", False)
    if not isinstance(enforce, bool):
        errors.append("profile_invalid: residency.enforce must be true or false")
        return errors

    if enforce:
        ar = res.get("allowed_regions")
        if not isinstance(ar, dict) or not ar:
            errors.append("missing_allowlist: residency.enforce is true but residency.allowed_regions is missing or empty")
        else:
            for prov, regions in ar.items():
                if prov not in PROVIDERS:
                    errors.append(
                        f"profile_invalid: residency.allowed_regions provider '{prov}' must be one of {list(PROVIDERS)}"
                    )
                    continue
                if not isinstance(regions, list) or not regions:
                    errors.append(
                        f"missing_allowlist: residency.allowed_regions.{prov} must be a non-empty list of region names"
                    )
                    continue
                for idx, region in enumerate(regions):
                    if not isinstance(region, str) or not REGION_CODE_RE.match(region.strip().lower()):
                        errors.append(
                            f"profile_invalid: residency.allowed_regions.{prov}[{idx}] has invalid region format '{region}'"
                        )

    return errors


def validate_profile_catalog(
    profile: dict[str, Any],
    catalog: dict[str, dict[str, str]],
) -> list[str]:
    """Ensure every region in residency.allowed_regions exists in the canonical catalog."""
    errors: list[str] = []
    res = profile.get("residency") or {}
    if not res.get("enforce", False):
        return errors

    ar = res.get("allowed_regions")
    if not isinstance(ar, dict) or not ar:
        return ["missing_allowlist: residency.allowed_regions must be a non-empty mapping"]

    for prov, regions in ar.items():
        if not isinstance(regions, list):
            continue
        for region in regions:
            code = str(region).strip().lower()
            if code not in catalog:
                errors.append(
                    f"unknown_region_code: residency.allowed_regions.{prov} contains unknown region '{region}'"
                )

    return errors


def check_region_value(
    source: str,
    raw_value: str,
    allowed_regions: set[str],
    catalog: dict[str, dict[str, str]],
) -> list[str]:
    cleaned = raw_value.strip()
    if not cleaned:
        return [f"missing_region: {source} has an empty region value"]

    code = normalize_region_or_az(cleaned)
    if code not in catalog:
        return [f"unknown_region_code: {source} resolved to unknown region '{cleaned}'"]

    if code == "local":
        return []

    if code not in allowed_regions:
        return [
            f"region_outside_allowlist: {source} resolved to '{code}', "
            f"which is outside allowed_regions {sorted(allowed_regions)}"
        ]
    return []


def extract_region_from_endpoint(endpoint: str, catalog: dict[str, dict[str, str]]) -> str | None:
    """Extract a region code from a URL or hostname if it is region-qualified."""
    candidate = endpoint.strip()
    if not candidate:
        return None
    parsed = urlparse(candidate if "://" in candidate else f"https://{candidate}")
    host = (parsed.hostname or "").lower().rstrip(".")
    if not host:
        return None

    for pattern in ENDPOINT_REGION_PATTERNS:
        match = pattern.search(host)
        if match:
            return match.group(1).lower()

    labels = host.split(".")
    for label in labels:
        if label != "local" and label in catalog:
            return label
    return None


def check_endpoint(
    source: str,
    endpoint: str,
    allowed_regions: set[str],
    catalog: dict[str, dict[str, str]],
) -> list[str]:
    region = extract_region_from_endpoint(endpoint, catalog)
    if region is None:
        return []
    return check_region_value(
        f"{source} ({endpoint})",
        region,
        allowed_regions,
        catalog,
    )


def check_adapter_file(
    path: Path,
    allowed_by_provider: dict[str, set[str]],
    all_allowed: set[str],
    catalog: dict[str, dict[str, str]],
) -> list[str]:
    errors: list[str] = []
    data = load_yaml_or_json(path)
    cloud = (data.get("global") or {}).get("cloud") or {}
    provider = str(cloud.get("provider") or "").strip().lower()

    if provider == "local":
        return []

    if provider in PROVIDERS:
        allowed_regions = allowed_by_provider.get(provider)
        if not allowed_regions:
            return [
                f"region_outside_allowlist: {path} uses provider '{provider}' which has no allowed_regions in profile"
            ]
    else:
        allowed_regions = all_allowed

    if "region" in cloud:
        errors.extend(
            check_region_value(
                f"{path}:global.cloud.region",
                str(cloud.get("region") or ""),
                allowed_regions,
                catalog,
            )
        )
    elif "location" in cloud:
        errors.extend(
            check_region_value(
                f"{path}:global.cloud.location",
                str(cloud.get("location") or ""),
                allowed_regions,
                catalog,
            )
        )
    else:
        errors.append(f"missing_region: {path} does not declare global.cloud.region or global.cloud.location")

    db = cloud.get("database") or {}
    if isinstance(db, dict) and db.get("host"):
        errors.extend(
            check_endpoint(
                f"{path}:global.cloud.database.host",
                str(db["host"]),
                allowed_regions,
                catalog,
            )
        )
    endpoints = cloud.get("endpoints") or data.get("endpoints") or {}
    if isinstance(endpoints, dict):
        for key, val in endpoints.items():
            if isinstance(val, str):
                errors.extend(
                    check_endpoint(
                        f"{path}:endpoints.{key}",
                        val,
                        allowed_regions,
                        catalog,
                    )
                )
    return errors


def parse_hcl_variable_defaults(path: Path) -> dict[str, Any]:
    """Extract simple string and string-list defaults from HCL variable blocks."""
    text = path.read_text(encoding="utf-8")
    extracted: dict[str, Any] = {}
    var_block_re = re.compile(r'variable\s+"([^"]+)"\s*\{(.*?)\n\}', re.DOTALL)
    for match in var_block_re.finditer(text):
        name = match.group(1)
        body = match.group(2)
        str_default = re.search(r'default\s*=\s*"([^"]*)"', body)
        if str_default:
            extracted[name] = str_default.group(1)
            continue
        list_default = re.search(r"default\s*=\s*\[([^\]]*)\]", body, re.DOTALL)
        if list_default:
            items = re.findall(r'"([^"]+)"', list_default.group(1))
            extracted[name] = items
    return extracted


def check_iac_vars_file(
    path: Path,
    allowed_regions: set[str],
    catalog: dict[str, dict[str, str]],
) -> list[str]:
    errors: list[str] = []
    if path.suffix == ".tf":
        data = parse_hcl_variable_defaults(path)
    else:
        data = load_yaml_or_json(path)

    checked_any = False
    for key in ("region", "location", "cloud_region", "primary_region", "secondary_region"):
        if key in data and data[key] is not None:
            checked_any = True
            errors.extend(
                check_region_value(
                    f"{path}:{key}",
                    str(data[key]),
                    allowed_regions,
                    catalog,
                )
            )

    for list_key in ("availability_zones", "regions", "locations"):
        if list_key in data and isinstance(data[list_key], list):
            checked_any = True
            for idx, item in enumerate(data[list_key]):
                errors.extend(
                    check_region_value(
                        f"{path}:{list_key}[{idx}]",
                        str(item),
                        allowed_regions,
                        catalog,
                    )
                )

    for key, val in data.items():
        if isinstance(val, str) and any(tok in key.lower() for tok in ("endpoint", "host", "url", "uri")):
            checked_any = True
            errors.extend(
                check_endpoint(
                    f"{path}:{key}",
                    val,
                    allowed_regions,
                    catalog,
                )
            )

    if not checked_any:
        errors.append(f"missing_region: {path} contains no region, location, or availability_zones variables")
    return errors


def evaluate_residency(
    profile_path: Path,
    adapters: list[Path] | None = None,
    iac_vars: list[Path] | None = None,
    endpoints: list[str] | None = None,
    provider: str | None = None,
    catalog_path: Path = DEFAULT_CATALOG_PATH,
) -> tuple[bool, list[str]]:
    catalog = load_region_catalog(catalog_path)
    try:
        profile = load_yaml_or_json(profile_path)
    except Exception as exc:
        return False, [f"profile_load_error: {exc}"]

    errors = validate_profile_structure(profile)
    errors.extend(validate_profile_catalog(profile, catalog))
    if errors:
        return False, errors

    residency = profile.get("residency") or {}
    if not residency.get("enforce", False):
        return True, []

    allowed_by_provider: dict[str, set[str]] = {
        prov: {r.strip().lower() for r in regions}
        for prov, regions in residency["allowed_regions"].items()
    }
    all_allowed: set[str] = set().union(*allowed_by_provider.values())

    if provider:
        if provider not in allowed_by_provider:
            return False, [
                f"region_outside_allowlist: provider '{provider}' has no allowed_regions in profile"
            ]
        target_allowed = allowed_by_provider[provider]
    else:
        target_allowed = all_allowed

    for adapter_path in adapters or []:
        errors.extend(
            check_adapter_file(adapter_path, allowed_by_provider, all_allowed, catalog)
        )

    for iac_path in iac_vars or []:
        errors.extend(check_iac_vars_file(iac_path, target_allowed, catalog))

    for idx, ep in enumerate(endpoints or []):
        errors.extend(check_endpoint(f"endpoint[{idx}]", ep, target_allowed, catalog))

    return len(errors) == 0, errors


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Validate unified compliance-profile.yaml and enforce residency.allowed_regions "
            "across adapters, IaC vars, and service endpoints."
        )
    )
    parser.add_argument("--profile", required=True, type=Path, help="Path to compliance-profile.yaml")
    parser.add_argument("--catalog", type=Path, default=DEFAULT_CATALOG_PATH, help="Path to region-catalog.json")
    parser.add_argument("--provider", choices=PROVIDERS, help="Optional provider scope for IaC vars and endpoints")
    parser.add_argument("--adapter", action="append", default=[], type=Path, help="Adapter values YAML file")
    parser.add_argument("--iac-vars", action="append", default=[], type=Path, help="IaC variables file (.json, .yaml, .tf)")
    parser.add_argument("--endpoint", action="append", default=[], help="Service endpoint URL or hostname")
    parser.add_argument("--json", action="store_true", dest="json_output", help="Emit JSON result summary")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    ok, errors = evaluate_residency(
        profile_path=args.profile,
        adapters=args.adapter,
        iac_vars=args.iac_vars,
        endpoints=args.endpoint,
        provider=args.provider,
        catalog_path=args.catalog,
    )

    if args.json_output:
        print(json.dumps({"ok": ok, "profile": str(args.profile), "errors": errors}, indent=2))
    else:
        if ok:
            print(f"data-residency: ok ({args.profile})")
        else:
            print(f"data-residency: FAIL ({args.profile})", file=sys.stderr)
            for err in errors:
                print(f"  - {err}", file=sys.stderr)

    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())

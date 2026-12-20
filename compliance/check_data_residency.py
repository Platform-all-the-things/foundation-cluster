#!/usr/bin/env python3
"""Data-residency compliance profile validator and region allowlist checker.

Validates a client compliance-profile.yaml against compliance-profile.schema.json
and region-catalog.json, then verifies that adapter values, IaC stack variables,
and service endpoints resolve only to regions inside residency.allowed_regions.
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

try:
    import jsonschema
except ImportError:  # pragma: no cover - optional outside CI
    jsonschema = None

COMPLIANCE_DIR = Path(__file__).resolve().parent
DEFAULT_SCHEMA_PATH = COMPLIANCE_DIR / "schema" / "compliance-profile.schema.json"
DEFAULT_CATALOG_PATH = COMPLIANCE_DIR / "region-catalog.json"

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


def validate_profile_structure(profile: Any, schema_path: Path = DEFAULT_SCHEMA_PATH) -> list[str]:
    """Validate compliance profile against JSON Schema (and structural fallback)."""
    errors: list[str] = []
    schema = load_json(schema_path)

    if jsonschema is not None:
        validator = jsonschema.Draft202012Validator(schema)
        for err in sorted(validator.iter_errors(profile), key=lambda e: list(e.absolute_path)):
            loc = ".".join(str(p) for p in err.absolute_path) or "<root>"
            errors.append(f"schema violation at {loc}: {err.message}")
        return errors

    # Belt-and-suspenders structural validation if jsonschema is not installed.
    if not isinstance(profile, dict):
        return ["schema violation at <root>: profile must be an object"]

    allowed_top = {"apiVersion", "kind", "metadata", "region_sets", "residency"}
    extra_top = set(profile.keys()) - allowed_top
    if extra_top:
        errors.append(f"schema violation at <root>: unexpected properties {sorted(extra_top)}")

    if profile.get("apiVersion") != "compliance.platform.example/v1":
        errors.append("schema violation at apiVersion: must be 'compliance.platform.example/v1'")
    if profile.get("kind") != "ComplianceProfile":
        errors.append("schema violation at kind: must be 'ComplianceProfile'")

    metadata = profile.get("metadata")
    if not isinstance(metadata, dict):
        errors.append("schema violation at metadata: required object")
    else:
        for req in ("name", "client", "framework"):
            if not isinstance(metadata.get(req), str) or not metadata[req].strip():
                errors.append(f"schema violation at metadata.{req}: required non-empty string")

    residency = profile.get("residency")
    if not isinstance(residency, dict):
        errors.append("schema violation at residency: required object")
    else:
        allowed_regions = residency.get("allowed_regions")
        if not isinstance(allowed_regions, list) or len(allowed_regions) == 0:
            errors.append("schema violation at residency.allowed_regions: required non-empty list")
        else:
            for idx, r in enumerate(allowed_regions):
                if not isinstance(r, str) or not REGION_CODE_RE.match(r):
                    errors.append(f"schema violation at residency.allowed_regions[{idx}]: invalid region format")

    return errors


def validate_profile_catalog(
    profile: dict[str, Any],
    catalog: dict[str, dict[str, str]],
) -> list[str]:
    """Ensure every region in allowed_regions and region_sets exists in the catalog."""
    errors: list[str] = []
    residency = profile.get("residency") or {}
    allowed_regions = residency.get("allowed_regions")
    if not isinstance(allowed_regions, list) or not allowed_regions:
        errors.append("missing_allowlist: residency.allowed_regions must be a non-empty list")
        return errors

    for region in allowed_regions:
        code = region.strip().lower()
        if code not in catalog:
            errors.append(f"unknown_region_code: residency.allowed_regions contains unknown region '{region}'")

    region_sets = profile.get("region_sets") or {}
    if isinstance(region_sets, dict):
        for set_name, set_cfg in region_sets.items():
            if not isinstance(set_cfg, dict):
                continue
            for region in set_cfg.get("regions", []):
                code = str(region).strip().lower()
                if code not in catalog:
                    errors.append(
                        f"unknown_region_code: region_sets.{set_name} contains unknown region '{region}'"
                    )

        active_set = residency.get("active_set")
        if active_set is not None and active_set not in region_sets:
            errors.append(f"invalid_active_set: residency.active_set '{active_set}' is not defined in region_sets")

    return errors


def check_region_value(
    source: str,
    raw_value: str,
    allowed_regions: set[str],
    catalog: dict[str, dict[str, str]],
    allow_local_dev: bool,
) -> list[str]:
    cleaned = raw_value.strip()
    if not cleaned:
        return [f"missing_region: {source} has an empty region value"]

    code = normalize_region_or_az(cleaned)
    if code not in catalog:
        return [f"unknown_region_code: {source} resolved to unknown region '{cleaned}'"]

    if code == "local" and allow_local_dev:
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

    # Fallback: check dot-separated labels against catalog (excluding generic 'local').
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
    allow_local_dev: bool,
) -> list[str]:
    region = extract_region_from_endpoint(endpoint, catalog)
    if region is None:
        return []
    return check_region_value(
        f"{source} ({endpoint})",
        region,
        allowed_regions,
        catalog,
        allow_local_dev,
    )


def check_adapter_file(
    path: Path,
    allowed_regions: set[str],
    catalog: dict[str, dict[str, str]],
    allow_local_dev: bool,
    enforce_endpoints: bool,
) -> list[str]:
    errors: list[str] = []
    data = load_yaml_or_json(path)
    cloud = (data.get("global") or {}).get("cloud") or {}

    if "region" in cloud:
        errors.extend(
            check_region_value(
                f"{path}:global.cloud.region",
                str(cloud.get("region") or ""),
                allowed_regions,
                catalog,
                allow_local_dev,
            )
        )
    elif "location" in cloud:
        errors.extend(
            check_region_value(
                f"{path}:global.cloud.location",
                str(cloud.get("location") or ""),
                allowed_regions,
                catalog,
                allow_local_dev,
            )
        )
    else:
        errors.append(f"missing_region: {path} does not declare global.cloud.region or global.cloud.location")

    if enforce_endpoints:
        db = cloud.get("database") or {}
        if isinstance(db, dict) and db.get("host"):
            errors.extend(
                check_endpoint(
                    f"{path}:global.cloud.database.host",
                    str(db["host"]),
                    allowed_regions,
                    catalog,
                    allow_local_dev,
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
                            allow_local_dev,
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
    allow_local_dev: bool,
    enforce_endpoints: bool,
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
                    allow_local_dev,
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
                        allow_local_dev,
                    )
                )

    if enforce_endpoints:
        for key, val in data.items():
            if isinstance(val, str) and any(tok in key.lower() for tok in ("endpoint", "host", "url", "uri")):
                checked_any = True
                errors.extend(
                    check_endpoint(
                        f"{path}:{key}",
                        val,
                        allowed_regions,
                        catalog,
                        allow_local_dev,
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
    schema_path: Path = DEFAULT_SCHEMA_PATH,
    catalog_path: Path = DEFAULT_CATALOG_PATH,
) -> tuple[bool, list[str]]:
    catalog = load_region_catalog(catalog_path)
    try:
        profile = load_yaml_or_json(profile_path)
    except Exception as exc:
        return False, [f"profile_load_error: {exc}"]

    errors = validate_profile_structure(profile, schema_path=schema_path)
    errors.extend(validate_profile_catalog(profile, catalog))
    if errors:
        return False, errors

    residency = profile["residency"]
    allowed_regions = {r.strip().lower() for r in residency["allowed_regions"]}
    allow_local_dev = bool(residency.get("allow_local_dev", False))
    enforce_endpoints = bool(residency.get("enforce_endpoints", True))

    for adapter_path in adapters or []:
        errors.extend(
            check_adapter_file(adapter_path, allowed_regions, catalog, allow_local_dev, enforce_endpoints)
        )

    for iac_path in iac_vars or []:
        errors.extend(
            check_iac_vars_file(iac_path, allowed_regions, catalog, allow_local_dev, enforce_endpoints)
        )

    if enforce_endpoints:
        for idx, ep in enumerate(endpoints or []):
            errors.extend(
                check_endpoint(f"endpoint[{idx}]", ep, allowed_regions, catalog, allow_local_dev)
            )

    return len(errors) == 0, errors


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Validate compliance-profile.yaml and enforce allowed_regions across adapters, IaC vars, and endpoints."
    )
    parser.add_argument("--profile", required=True, type=Path, help="Path to compliance-profile.yaml")
    parser.add_argument("--schema", type=Path, default=DEFAULT_SCHEMA_PATH, help="Path to JSON Schema")
    parser.add_argument("--catalog", type=Path, default=DEFAULT_CATALOG_PATH, help="Path to region-catalog.json")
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
        schema_path=args.schema,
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

#!/usr/bin/env python3
"""Check PostgreSQL PITR restore drill results against compliance-profile.yaml RTO/RPO targets.

Reads availability.rto_minutes and availability.rpo_minutes from the repository's
unified compliance-profile.yaml format (version: 1, name, residency, availability,
keys, exceptions), reads a restore drill result (and optional row-41
pitr_manifest.py manifest.json), and fails loudly if measured recovery time (RTO)
or recovery point (RPO) exceeds the tier target.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import datetime
from pathlib import Path

import yaml

ALLOWED_TOP_LEVEL_KEYS = {"version", "name", "residency", "availability", "keys", "retention", "exceptions"}
ALLOWED_AVAILABILITY_KEYS = {"multi_zone_database", "rto_minutes", "rpo_minutes"}
TARGET_TIERS = ("staging", "production")
ALL_DRILL_TIERS = ("local", "staging", "production")
SHA256_RE = re.compile(r"^[a-f0-9]{64}$")


def _parse_iso(ts: str, field: str) -> datetime:
    if not isinstance(ts, str) or not ts:
        raise ValueError(f"{field} must be a non-empty ISO-8601 timestamp")
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00"))
    except ValueError as exc:
        raise ValueError(f"invalid ISO-8601 timestamp for {field}: {ts!r}") from exc


def load_profile(path: Path) -> dict:
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"{path}: expected YAML/JSON mapping")
    return data


def validate_profile_availability(profile: dict) -> None:
    """Validate availability section of the unified compliance-profile.yaml."""
    if not isinstance(profile, dict):
        raise ValueError("compliance profile must be a mapping")

    extra_top = set(profile.keys()) - ALLOWED_TOP_LEVEL_KEYS
    if extra_top:
        raise ValueError(f"unexpected top-level keys in compliance profile: {sorted(extra_top)}")
    if profile.get("version") != 1:
        raise ValueError("compliance profile version must be 1")
    name = profile.get("name")
    if not isinstance(name, str) or not name.strip():
        raise ValueError("compliance profile name must be a non-empty string")

    avail = profile.get("availability")
    if avail is None:
        avail = {}
    if not isinstance(avail, dict):
        raise ValueError("availability must be a mapping")

    extra_avail = set(avail.keys()) - ALLOWED_AVAILABILITY_KEYS
    if extra_avail:
        raise ValueError(f"availability has unexpected keys: {sorted(extra_avail)}")

    if "multi_zone_database" in avail and not isinstance(avail["multi_zone_database"], bool):
        raise ValueError("availability.multi_zone_database must be a boolean")

    for key in ("rto_minutes", "rpo_minutes"):
        mapping = avail.get(key)
        if mapping is None:
            continue
        if not isinstance(mapping, dict):
            raise ValueError(f"availability.{key} must be a mapping")
        for tier_name, minutes in mapping.items():
            if tier_name not in TARGET_TIERS:
                raise ValueError(
                    f"availability.{key} tier {tier_name!r} must be one of {list(TARGET_TIERS)}"
                )
            if isinstance(minutes, bool) or not isinstance(minutes, int) or minutes <= 0:
                raise ValueError(
                    f"availability.{key}.{tier_name} must be a positive integer number of minutes"
                )
        if "production" in mapping and "staging" in mapping:
            if mapping["production"] > mapping["staging"]:
                raise ValueError(
                    f"availability.{key}.production ({mapping['production']}) "
                    f"must be <= staging ({mapping['staging']})"
                )


def verify_pitr_manifest_alignment(manifest: dict, drill: dict) -> None:
    if not isinstance(manifest, dict) or manifest.get("schema_version") != 1:
        raise ValueError("PITR manifest must be a JSON object with schema_version=1")
    files = manifest.get("files")
    if not isinstance(files, dict) or "base.tar.gz" not in files:
        raise ValueError("PITR manifest must include files['base.tar.gz']")
    base_meta = files["base.tar.gz"]
    if not isinstance(base_meta, dict) or not SHA256_RE.match(str(base_meta.get("sha256", ""))):
        raise ValueError("PITR manifest files['base.tar.gz'].sha256 must be a 64-char hex digest")

    if drill.get("backup_id") != manifest.get("backup_id"):
        raise ValueError(
            f"backup_id mismatch between drill ({drill.get('backup_id')!r}) "
            f"and PITR manifest ({manifest.get('backup_id')!r})"
        )
    if drill.get("restore_point") != manifest.get("restore_point"):
        raise ValueError(
            f"restore_point mismatch between drill ({drill.get('restore_point')!r}) "
            f"and PITR manifest ({manifest.get('restore_point')!r})"
        )


def extract_measurements(drill: dict) -> tuple[float, float]:
    if "measured_rto_seconds" in drill:
        rto = drill["measured_rto_seconds"]
        if isinstance(rto, bool) or not isinstance(rto, (int, float)):
            raise ValueError("measured_rto_seconds must be a number")
        measured_rto = float(rto)
    elif "restore_started_at" in drill and "restore_completed_at" in drill:
        started = _parse_iso(drill["restore_started_at"], "restore_started_at")
        completed = _parse_iso(drill["restore_completed_at"], "restore_completed_at")
        measured_rto = (completed - started).total_seconds()
    else:
        raise ValueError(
            "drill result must provide measured_rto_seconds or "
            "(restore_started_at and restore_completed_at)"
        )

    if "measured_rpo_seconds" in drill:
        rpo = drill["measured_rpo_seconds"]
        if isinstance(rpo, bool) or not isinstance(rpo, (int, float)):
            raise ValueError("measured_rpo_seconds must be a number")
        measured_rpo = float(rpo)
    elif "restore_point_at" in drill and "last_committed_at" in drill:
        rp = _parse_iso(drill["restore_point_at"], "restore_point_at")
        last_tx = _parse_iso(drill["last_committed_at"], "last_committed_at")
        measured_rpo = (last_tx - rp).total_seconds()
    else:
        raise ValueError(
            "drill result must provide measured_rpo_seconds or "
            "(restore_point_at and last_committed_at)"
        )

    if measured_rto < 0:
        raise ValueError(f"measured_rto_seconds must be >= 0, got {measured_rto}")
    if measured_rpo < 0:
        raise ValueError(f"measured_rpo_seconds must be >= 0, got {measured_rpo}")

    return measured_rto, measured_rpo


def evaluate_drill(
    profile: dict,
    drill: dict,
    manifest: dict | None = None,
) -> dict:
    validate_profile_availability(profile)

    if not isinstance(drill, dict):
        raise ValueError("drill result must be a JSON object")

    tier = drill.get("tier")
    if tier not in ALL_DRILL_TIERS:
        raise ValueError(f"unknown tier {tier!r}; expected one of {list(ALL_DRILL_TIERS)}")

    if manifest is not None:
        verify_pitr_manifest_alignment(manifest, drill)

    measured_rto, measured_rpo = extract_measurements(drill)

    if tier == "local":
        violations = [] if drill.get("restore_verified") is True else ["restore_verified is not true"]
        return {
            "ok": len(violations) == 0,
            "profile": profile["name"],
            "tier": tier,
            "backup_id": drill.get("backup_id", ""),
            "restore_point": drill.get("restore_point", ""),
            "measured_rto_seconds": measured_rto,
            "target_rto_seconds": None,
            "measured_rpo_seconds": measured_rpo,
            "target_rpo_seconds": None,
            "violations": violations,
        }

    avail = profile.get("availability") or {}
    rto_map = avail.get("rto_minutes") or {}
    rpo_map = avail.get("rpo_minutes") or {}
    if tier not in rto_map:
        raise ValueError(f"compliance profile missing availability.rto_minutes.{tier}")
    if tier not in rpo_map:
        raise ValueError(f"compliance profile missing availability.rpo_minutes.{tier}")

    target_rto_seconds = rto_map[tier] * 60
    target_rpo_seconds = rpo_map[tier] * 60

    violations: list[str] = []
    if drill.get("restore_verified") is not True:
        violations.append("restore_verified is not true")
    if measured_rto > target_rto_seconds:
        violations.append(
            f"measured RTO {measured_rto:.1f}s exceeds {tier} target "
            f"{target_rto_seconds}s ({rto_map[tier]}m)"
        )
    if measured_rpo > target_rpo_seconds:
        violations.append(
            f"measured RPO {measured_rpo:.1f}s exceeds {tier} target "
            f"{target_rpo_seconds}s ({rpo_map[tier]}m)"
        )

    return {
        "ok": len(violations) == 0,
        "profile": profile["name"],
        "tier": tier,
        "backup_id": drill.get("backup_id", ""),
        "restore_point": drill.get("restore_point", ""),
        "measured_rto_seconds": measured_rto,
        "target_rto_seconds": target_rto_seconds,
        "measured_rpo_seconds": measured_rpo,
        "target_rpo_seconds": target_rpo_seconds,
        "violations": violations,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--profile",
        type=Path,
        default=Path("compliance-profile.yaml"),
        help="Path to unified compliance-profile.yaml carrying availability.rto_minutes and rpo_minutes",
    )
    parser.add_argument(
        "--drill-result",
        type=Path,
        required=True,
        help="Path to PITR restore drill result JSON",
    )
    parser.add_argument(
        "--pitr-manifest",
        type=Path,
        default=None,
        help="Optional path to row-41 pitr_manifest.py manifest.json",
    )
    args = parser.parse_args(argv)

    try:
        profile = load_profile(args.profile)
        drill = json.loads(args.drill_result.read_text(encoding="utf-8"))
        manifest = (
            json.loads(args.pitr_manifest.read_text(encoding="utf-8"))
            if args.pitr_manifest is not None
            else None
        )
        result = evaluate_drill(profile, drill, manifest=manifest)
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    print(json.dumps(result, indent=2, sort_keys=True))
    if not result["ok"]:
        for v in result["violations"]:
            print(f"FAIL: {v}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

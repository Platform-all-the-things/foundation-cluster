#!/usr/bin/env python3
"""Check PostgreSQL PITR restore drill results against per-tier RTO and RPO targets.

Validates the tier targets file against compliance/schema/rto-rpo.schema.json,
reads a restore drill result (and optional row-41 pitr_manifest.py manifest.json),
and fails loudly if measured recovery time (RTO) or recovery point (RPO) exceeds
the target for the drill's tier.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import datetime
from pathlib import Path

REQUIRED_TIERS = ("local", "dev", "staging", "production")
SHA256_RE = re.compile(r"^[a-f0-9]{64}$")


def _parse_iso(ts: str, field: str) -> datetime:
    if not isinstance(ts, str) or not ts:
        raise ValueError(f"{field} must be a non-empty ISO-8601 timestamp")
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00"))
    except ValueError as exc:
        raise ValueError(f"invalid ISO-8601 timestamp for {field}: {ts!r}") from exc


def validate_targets_document(targets: dict, schema_path: Path | None = None) -> None:
    if not isinstance(targets, dict):
        raise ValueError("targets document must be a JSON object")

    if schema_path is not None:
        schema = json.loads(schema_path.read_text(encoding="utf-8"))
        try:
            import jsonschema  # type: ignore

            jsonschema.validate(instance=targets, schema=schema)
        except ModuleNotFoundError:
            pass

    allowed_top = {"schemaVersion", "availabilityTargets"}
    extra_top = set(targets.keys()) - allowed_top
    if extra_top:
        raise ValueError(f"unexpected top-level keys in targets: {sorted(extra_top)}")
    if targets.get("schemaVersion") != 1:
        raise ValueError("schemaVersion must be 1")

    avail = targets.get("availabilityTargets")
    if not isinstance(avail, dict) or set(avail.keys()) != {"tiers"}:
        raise ValueError("availabilityTargets must contain only 'tiers'")

    tiers = avail.get("tiers")
    if not isinstance(tiers, dict):
        raise ValueError("availabilityTargets.tiers must be an object")
    if set(tiers.keys()) != set(REQUIRED_TIERS):
        raise ValueError(
            f"availabilityTargets.tiers must define exactly {list(REQUIRED_TIERS)}, "
            f"got {sorted(tiers.keys())}"
        )

    allowed_tier_keys = {
        "rtoSeconds",
        "rpoSeconds",
        "backupFrequencySeconds",
        "drillEvidenceRequired",
    }
    for tier_name, cfg in tiers.items():
        if not isinstance(cfg, dict):
            raise ValueError(f"tier {tier_name!r} must be an object")
        extra = set(cfg.keys()) - allowed_tier_keys
        if extra:
            raise ValueError(f"tier {tier_name!r} has unexpected keys: {sorted(extra)}")
        rto = cfg.get("rtoSeconds")
        rpo = cfg.get("rpoSeconds")
        req_ev = cfg.get("drillEvidenceRequired")
        if isinstance(rto, bool) or not isinstance(rto, int) or rto < 1:
            raise ValueError(f"tier {tier_name!r}: rtoSeconds must be an integer >= 1")
        if isinstance(rpo, bool) or not isinstance(rpo, int) or rpo < 0:
            raise ValueError(f"tier {tier_name!r}: rpoSeconds must be an integer >= 0")
        if not isinstance(req_ev, bool):
            raise ValueError(f"tier {tier_name!r}: drillEvidenceRequired must be a boolean")
        if "backupFrequencySeconds" in cfg:
            bf = cfg["backupFrequencySeconds"]
            if isinstance(bf, bool) or not isinstance(bf, int) or bf < 1:
                raise ValueError(
                    f"tier {tier_name!r}: backupFrequencySeconds must be an integer >= 1"
                )

    if tiers["production"]["rtoSeconds"] > tiers["staging"]["rtoSeconds"]:
        raise ValueError("production rtoSeconds must be <= staging rtoSeconds")
    if tiers["production"]["rpoSeconds"] > tiers["staging"]["rpoSeconds"]:
        raise ValueError("production rpoSeconds must be <= staging rpoSeconds")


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
    targets: dict,
    drill: dict,
    schema_path: Path | None = None,
    manifest: dict | None = None,
) -> dict:
    validate_targets_document(targets, schema_path=schema_path)

    if not isinstance(drill, dict):
        raise ValueError("drill result must be a JSON object")

    tier = drill.get("tier")
    tiers = targets["availabilityTargets"]["tiers"]
    if tier not in tiers:
        raise ValueError(f"unknown tier {tier!r}; expected one of {list(REQUIRED_TIERS)}")

    if manifest is not None:
        verify_pitr_manifest_alignment(manifest, drill)

    measured_rto, measured_rpo = extract_measurements(drill)
    target = tiers[tier]
    target_rto = target["rtoSeconds"]
    target_rpo = target["rpoSeconds"]

    violations: list[str] = []
    if drill.get("restore_verified") is not True:
        violations.append("restore_verified is not true")
    if measured_rto > target_rto:
        violations.append(
            f"measured RTO {measured_rto:.1f}s exceeds {tier} target {target_rto}s"
        )
    if measured_rpo > target_rpo:
        violations.append(
            f"measured RPO {measured_rpo:.1f}s exceeds {tier} target {target_rpo}s"
        )

    return {
        "ok": len(violations) == 0,
        "tier": tier,
        "backup_id": drill.get("backup_id", ""),
        "restore_point": drill.get("restore_point", ""),
        "measured_rto_seconds": measured_rto,
        "target_rto_seconds": target_rto,
        "measured_rpo_seconds": measured_rpo,
        "target_rpo_seconds": target_rpo,
        "violations": violations,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--targets",
        type=Path,
        default=Path("compliance/profiles/rto-rpo.targets.json"),
        help="Path to per-tier RTO/RPO targets JSON",
    )
    parser.add_argument(
        "--schema",
        type=Path,
        default=Path("compliance/schema/rto-rpo.schema.json"),
        help="Path to RTO/RPO JSON Schema",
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
        targets = json.loads(args.targets.read_text(encoding="utf-8"))
        drill = json.loads(args.drill_result.read_text(encoding="utf-8"))
        manifest = (
            json.loads(args.pitr_manifest.read_text(encoding="utf-8"))
            if args.pitr_manifest is not None
            else None
        )
        result = evaluate_drill(targets, drill, schema_path=args.schema, manifest=manifest)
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

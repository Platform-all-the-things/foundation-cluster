#!/usr/bin/env python3
"""Build and verify SHA-256 manifests for PostgreSQL PITR base backups.

Used by scripts/test-pitr-restore-drill-kind.sh to ensure a backup archive is
present and bit-for-bit intact before any restore touches PGDATA. Missing or
corrupt backups fail loudly with a non-zero exit code.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

BACKUP_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{1,62}$")
REQUIRED_FILES = ("base.tar.gz",)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def validate_backup_id(backup_id: str) -> None:
    if not BACKUP_ID_RE.match(backup_id):
        raise ValueError(
            f"invalid backup_id {backup_id!r}: must match {BACKUP_ID_RE.pattern}"
        )


def build_manifest(backup_dir: Path, backup_id: str, restore_point: str) -> dict:
    validate_backup_id(backup_id)
    if not backup_dir.is_dir():
        raise FileNotFoundError(f"backup directory not found: {backup_dir}")

    files: dict[str, dict[str, object]] = {}
    for entry in sorted(backup_dir.iterdir()):
        if not entry.is_file() or entry.name == "manifest.json":
            continue
        files[entry.name] = {
            "sha256": sha256_file(entry),
            "bytes": entry.stat().st_size,
        }

    for req in REQUIRED_FILES:
        if req not in files:
            raise FileNotFoundError(
                f"required archive {req!r} missing in {backup_dir}"
            )

    manifest = {
        "schema_version": 1,
        "backup_id": backup_id,
        "restore_point": restore_point,
        "created_at": datetime.now(timezone.utc).isoformat(),
        "files": files,
    }
    (backup_dir / "manifest.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    return manifest


def verify_manifest(backup_dir: Path, expected_backup_id: str | None = None) -> dict:
    if expected_backup_id is not None:
        validate_backup_id(expected_backup_id)
    if not backup_dir.is_dir():
        raise FileNotFoundError(f"backup directory missing: {backup_dir}")

    manifest_path = backup_dir / "manifest.json"
    if not manifest_path.is_file():
        raise FileNotFoundError(f"backup manifest missing: {manifest_path}")

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise ValueError(f"corrupt manifest JSON in {manifest_path}: {exc}") from exc

    if not isinstance(manifest, dict) or manifest.get("schema_version") != 1:
        raise ValueError(f"unsupported manifest format in {manifest_path}")

    if expected_backup_id and manifest.get("backup_id") != expected_backup_id:
        raise ValueError(
            f"backup_id mismatch: expected {expected_backup_id!r}, got {manifest.get('backup_id')!r}"
        )

    files = manifest.get("files")
    if not isinstance(files, dict) or not files:
        raise ValueError(f"manifest in {manifest_path} lists no files")

    for req in REQUIRED_FILES:
        if req not in files:
            raise ValueError(f"manifest missing required file {req!r}")

    for filename, meta in files.items():
        if "/" in filename or "\\" in filename or filename in (".", ".."):
            raise ValueError(f"unsafe filename in manifest: {filename!r}")
        target = backup_dir / filename
        if not target.is_file():
            raise FileNotFoundError(f"missing archive file listed in manifest: {target}")
        if not isinstance(meta, dict) or not isinstance(meta.get("sha256"), str):
            raise ValueError(f"invalid checksum metadata for {filename!r}")
        actual = sha256_file(target)
        if actual != meta["sha256"]:
            raise ValueError(
                f"checksum mismatch (corrupt backup) for {filename}: "
                f"expected {meta['sha256']}, got {actual}"
            )

    return manifest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="PostgreSQL PITR backup manifest tool")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_build = sub.add_parser("build", help="Generate manifest.json for a backup directory")
    p_build.add_argument("--backup-dir", required=True, type=Path)
    p_build.add_argument("--backup-id", required=True)
    p_build.add_argument("--restore-point", required=True)

    p_verify = sub.add_parser("verify", help="Verify backup directory integrity before restore")
    p_verify.add_argument("--backup-dir", required=True, type=Path)
    p_verify.add_argument("--backup-id", default=None)

    args = parser.parse_args(argv)
    try:
        if args.cmd == "build":
            result = build_manifest(args.backup_dir, args.backup_id, args.restore_point)
            print(json.dumps({"status": "ok", "backup_id": result["backup_id"], "files": len(result["files"])}))
        else:
            result = verify_manifest(args.backup_dir, args.backup_id)
            print(json.dumps({"status": "verified", "backup_id": result["backup_id"], "restore_point": result["restore_point"]}))
        return 0
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

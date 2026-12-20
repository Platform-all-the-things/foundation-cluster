#!/usr/bin/env python3
"""X.509 certificate lifecycle verifier for gateway-tls and rotation harnesses.

Validates a PEM certificate using openssl CLI:
  - readable, valid X.509 PEM
  - not expired (with optional minimum remaining lifetime buffer)
  - already valid (notBefore <= now)
  - exact SAN DNS match (when --expected-san is provided)

Exits 0 on success and emits JSON metadata (serial, fingerprint_sha256,
not_before, not_after, sans). Exits non-zero loudly on any failure.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import subprocess
import sys
from pathlib import Path


def _run_openssl(args: list[str]) -> str:
    proc = subprocess.run(
        ["openssl", "x509", *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        err = proc.stderr.strip() or proc.stdout.strip() or "unknown openssl error"
        raise ValueError(f"failed to parse certificate: {err}")
    return proc.stdout.strip()


def _parse_openssl_date(raw: str) -> dt.datetime:
    # OpenSSL prints dates like: "Dec 20 13:45:00 2026 GMT"
    value = raw.split("=", 1)[1].strip() if "=" in raw else raw.strip()
    return dt.datetime.strptime(value, "%b %d %H:%M:%S %Y %Z").replace(
        tzinfo=dt.timezone.utc
    )


def _extract_dns_sans(cert_path: Path) -> list[str]:
    text = _run_openssl(["-in", str(cert_path), "-noout", "-ext", "subjectAltName"])
    sans: list[str] = []
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("X509v3 Subject Alternative Name"):
            continue
        for entry in line.split(","):
            entry = entry.strip()
            if entry.startswith("DNS:"):
                sans.append(entry[4:].strip())
    return sans


def verify_certificate(
    cert_path: Path,
    expected_san: str | None = None,
    min_remaining_seconds: int = 0,
    now: dt.datetime | None = None,
) -> dict[str, object]:
    if not cert_path.is_file():
        raise ValueError(f"certificate file not found: {cert_path}")

    current = now or dt.datetime.now(dt.timezone.utc)

    serial_raw = _run_openssl(["-in", str(cert_path), "-noout", "-serial"])
    serial = serial_raw.split("=", 1)[1].strip()

    fp_raw = _run_openssl(["-in", str(cert_path), "-noout", "-fingerprint", "-sha256"])
    fingerprint = fp_raw.split("=", 1)[1].strip()

    dates_raw = _run_openssl(["-in", str(cert_path), "-noout", "-dates"])
    not_before: dt.datetime | None = None
    not_after: dt.datetime | None = None
    for line in dates_raw.splitlines():
        if line.startswith("notBefore="):
            not_before = _parse_openssl_date(line)
        elif line.startswith("notAfter="):
            not_after = _parse_openssl_date(line)
    if not_before is None or not_after is None:
        raise ValueError("certificate is missing notBefore or notAfter date")

    if current < not_before:
        raise ValueError(
            f"certificate is not yet valid: notBefore={not_before.isoformat()} now={current.isoformat()}"
        )

    if current >= not_after:
        raise ValueError(
            f"certificate is expired: notAfter={not_after.isoformat()} now={current.isoformat()}"
        )

    remaining_seconds = int((not_after - current).total_seconds())
    if remaining_seconds < min_remaining_seconds:
        raise ValueError(
            f"certificate remaining lifetime {remaining_seconds}s is below minimum {min_remaining_seconds}s"
        )

    sans = _extract_dns_sans(cert_path)
    if expected_san is not None:
        if expected_san not in sans:
            raise ValueError(
                f"certificate SAN mismatch: expected DNS:{expected_san}, got {sans or ['<none>']}"
            )

    return {
        "ok": True,
        "serial": serial,
        "fingerprint_sha256": fingerprint,
        "not_before": not_before.isoformat(),
        "not_after": not_after.isoformat(),
        "remaining_seconds": remaining_seconds,
        "sans": sans,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify X.509 certificate lifecycle invariants")
    parser.add_argument("--cert", required=True, type=Path, help="Path to PEM certificate file")
    parser.add_argument("--expected-san", default=None, help="Required exact DNS SAN entry")
    parser.add_argument(
        "--min-remaining-seconds",
        type=int,
        default=0,
        help="Minimum remaining validity before expiry (seconds)",
    )
    args = parser.parse_args(argv)

    try:
        result = verify_certificate(
            cert_path=args.cert,
            expected_san=args.expected_san,
            min_remaining_seconds=args.min_remaining_seconds,
        )
    except ValueError as exc:
        print(json.dumps({"ok": False, "error": str(exc)}), file=sys.stderr)
        return 1

    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

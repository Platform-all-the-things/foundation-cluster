"""Unit tests for scripts/verify_tls_cert.py (A5 certificate lifecycle harness)."""

from __future__ import annotations

import datetime as dt
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import verify_tls_cert  # noqa: E402


def _make_self_signed_cert(
    workdir: Path,
    name: str,
    san_dns: str,
    days: int = 7,
) -> Path:
    key_path = workdir / f"{name}.key"
    cert_path = workdir / f"{name}.crt"
    ext_path = workdir / f"{name}.ext"
    ext_path.write_text(f"subjectAltName=DNS:{san_dns}\n", encoding="utf-8")

    subprocess.run(
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-keyout",
            str(key_path),
            "-out",
            str(cert_path),
            "-days",
            str(days),
            "-subj",
            f"/CN={san_dns}",
            "-addext",
            f"subjectAltName=DNS:{san_dns}",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return cert_path


class TestVerifyTlsCert(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.workdir = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_valid_cert_with_matching_san_passes(self) -> None:
        cert = _make_self_signed_cert(self.workdir, "valid", "gateway-tls.local.invalid", days=7)
        result = verify_tls_cert.verify_certificate(
            cert,
            expected_san="gateway-tls.local.invalid",
            min_remaining_seconds=3600,
        )
        self.assertTrue(result["ok"])
        self.assertIn("gateway-tls.local.invalid", result["sans"])
        self.assertTrue(str(result["serial"]))
        self.assertTrue(str(result["fingerprint_sha256"]))

    def test_negative_wrong_san_rejected(self) -> None:
        cert = _make_self_signed_cert(self.workdir, "wrong-san", "other.local.invalid", days=7)
        with self.assertRaises(ValueError) as ctx:
            verify_tls_cert.verify_certificate(cert, expected_san="gateway-tls.local.invalid")
        self.assertIn("SAN mismatch", str(ctx.exception))

    def test_negative_expired_cert_rejected(self) -> None:
        cert = _make_self_signed_cert(self.workdir, "short", "gateway-tls.local.invalid", days=1)
        future = dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=5)
        with self.assertRaises(ValueError) as ctx:
            verify_tls_cert.verify_certificate(
                cert,
                expected_san="gateway-tls.local.invalid",
                now=future,
            )
        self.assertIn("expired", str(ctx.exception))

    def test_negative_near_expiry_rejected(self) -> None:
        cert = _make_self_signed_cert(self.workdir, "soon", "gateway-tls.local.invalid", days=1)
        with self.assertRaises(ValueError) as ctx:
            verify_tls_cert.verify_certificate(
                cert,
                expected_san="gateway-tls.local.invalid",
                min_remaining_seconds=7 * 24 * 3600,
            )
        self.assertIn("remaining lifetime", str(ctx.exception))

    def test_negative_corrupt_pem_rejected(self) -> None:
        bad = self.workdir / "bad.crt"
        bad.write_text("not a certificate\n", encoding="utf-8")
        with self.assertRaises(ValueError) as ctx:
            verify_tls_cert.verify_certificate(bad)
        self.assertIn("failed to parse certificate", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()

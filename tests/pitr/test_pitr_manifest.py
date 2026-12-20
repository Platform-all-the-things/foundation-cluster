import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import pitr_manifest  # noqa: E402


class PitrManifestTests(unittest.TestCase):
    def _make_backup(self, root: Path, backup_id: str = "backup-001") -> Path:
        bdir = root / backup_id
        bdir.mkdir(parents=True, exist_ok=True)
        (bdir / "base.tar.gz").write_bytes(b"\x1f\x8b\x08\x00fake-base-backup-bytes")
        (bdir / "pg_wal.tar.gz").write_bytes(b"\x1f\x8b\x08\x00fake-wal-bytes")
        return bdir

    def test_build_and_verify_valid_backup(self):
        with tempfile.TemporaryDirectory() as tmp:
            bdir = self._make_backup(Path(tmp))
            built = pitr_manifest.build_manifest(bdir, "backup-001", "before_accidental_delete")
            verified = pitr_manifest.verify_manifest(bdir, "backup-001")
            self.assertEqual(built["backup_id"], verified["backup_id"])
            self.assertEqual(verified["restore_point"], "before_accidental_delete")

    def test_negative_missing_backup_directory_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            missing = Path(tmp) / "does-not-exist-999"
            with self.assertRaisesRegex(FileNotFoundError, "backup directory missing"):
                pitr_manifest.verify_manifest(missing, "does-not-exist-999")

    def test_negative_corrupt_archive_fails_checksum(self):
        with tempfile.TemporaryDirectory() as tmp:
            bdir = self._make_backup(Path(tmp))
            pitr_manifest.build_manifest(bdir, "backup-001", "rp-1")
            # Tamper with a single byte in base.tar.gz
            raw = bytearray((bdir / "base.tar.gz").read_bytes())
            raw[-1] ^= 0xFF
            (bdir / "base.tar.gz").write_bytes(bytes(raw))
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                pitr_manifest.verify_manifest(bdir, "backup-001")

    def test_negative_missing_archive_file_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            bdir = self._make_backup(Path(tmp))
            pitr_manifest.build_manifest(bdir, "backup-001", "rp-1")
            (bdir / "base.tar.gz").unlink()
            with self.assertRaisesRegex(FileNotFoundError, "missing archive file"):
                pitr_manifest.verify_manifest(bdir, "backup-001")

    def test_negative_corrupt_manifest_json_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            bdir = self._make_backup(Path(tmp))
            (bdir / "manifest.json").write_text("{not-valid-json", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "corrupt manifest JSON"):
                pitr_manifest.verify_manifest(bdir, "backup-001")

    def test_negative_backup_id_mismatch_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            bdir = self._make_backup(Path(tmp))
            pitr_manifest.build_manifest(bdir, "backup-001", "rp-1")
            with self.assertRaisesRegex(ValueError, "backup_id mismatch"):
                pitr_manifest.verify_manifest(bdir, "backup-002")

    def test_negative_invalid_backup_id_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            bdir = self._make_backup(Path(tmp))
            with self.assertRaisesRegex(ValueError, "invalid backup_id"):
                pitr_manifest.build_manifest(bdir, "../escape", "rp-1")

    def test_negative_cli_exits_nonzero_on_corrupt_backup(self):
        with tempfile.TemporaryDirectory() as tmp:
            bdir = self._make_backup(Path(tmp))
            self.assertEqual(
                pitr_manifest.main(["build", "--backup-dir", str(bdir), "--backup-id", "backup-001", "--restore-point", "rp-1"]),
                0,
            )
            (bdir / "base.tar.gz").write_bytes(b"corrupted")
            self.assertEqual(
                pitr_manifest.main(["verify", "--backup-dir", str(bdir), "--backup-id", "backup-001"]),
                1,
            )


if __name__ == "__main__":
    unittest.main()

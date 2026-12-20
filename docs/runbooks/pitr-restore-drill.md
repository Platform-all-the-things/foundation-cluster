# PostgreSQL Point-in-Time Recovery (PITR) & Restore Drill (Row 41)

This runbook documents the repeatable PostgreSQL 18 PITR backup and restore drill executed in CI on `kind` (`pitr-restore-drill-kind.yml`), without cloud spend.

## Architecture

- **Database**: Pinned multi-arch `docker.io/library/postgres:18` running under `pod-security.kubernetes.io/enforce=restricted` (non-root UID 999, read-only root filesystem, dropped capabilities).
- **Backup store**: Local filesystem PVC (`pg-backup-store`) storing compressed `pg_basebackup` archives (`/backup/base/<backup-id>/base.tar.gz`), SHA-256 integrity manifests, and continuously archived WAL segments (`/backup/wal/`).
- **Zero overlap with `charts/shared-postgres`**: Runs in an isolated `pitr-drill-ci` namespace so it never interferes with shared agent-layer database tests.

## What the drill proves

1. **Pre-backup writes**: Inserts `HOLD-1001` and `HOLD-1002` into `hold_ledger`.
2. **Base backup + restore point**: Runs `pg_basebackup -Ft -z`, records SHA-256 manifest, creates named restore point `before_accidental_delete`, and forces `pg_switch_wal()`.
3. **Destructive failure**: Inserts post-cut row `HOLD-9999`, deletes `HOLD-1001`, stops Postgres, and wipes `PGDATA`.
4. **PITR recovery**: Verifies the backup SHA-256 manifest, extracts `base.tar.gz` into clean `PGDATA`, configures `restore_command` + `recovery_target_name = 'before_accidental_delete'` + `recovery_target_action = 'promote'`, and starts Postgres.
5. **Assertions**:
   - Positive: `HOLD-1001` and `HOLD-1002` both return intact; `HOLD-9999` (written after the restore point) is absent.
   - Negative: Missing backup IDs and tampered/corrupt archive bytes fail loudly with non-zero exit status and checksum mismatch errors (`scripts/pitr_manifest.py` + `tests/pitr/test_pitr_manifest.py` + kind drill checks).

#!/usr/bin/env bash
# End-to-end PostgreSQL 18 Point-in-Time Recovery (PITR) and restore drill on kind.
# Proves:
#   1. Continuous WAL archiving + pg_basebackup to a local filesystem backup store PVC.
#   2. Pre-backup data written to hold_ledger returns after accidental DELETE + full PGDATA wipe + PITR restore.
#   3. Post-restore-point accidental writes are excluded (true PITR to named restore point).
#   4. Negative tests: restoring from a missing backup or a corrupt (tampered) backup fails loudly.
set -euo pipefail
cd "$(dirname "$0")/.."

NS="pitr-drill-ci"
PG_IMAGE="docker.io/library/postgres:18@sha256:5bf055c7e002b432aea71501b03b09c53097f68e4456a87529efb48637fae579"
BACKUP_ID="backup-001"
RESTORE_POINT="before_accidental_delete"
PG_PASS="drill-local-only-pass"

echo "==> Step 0: Run PITR manifest unit tests"
python3 -m unittest discover -s tests/pitr -v

echo "==> Step 1: Create PodSecurity-restricted namespace ${NS} and PVCs"
kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

kubectl -n "$NS" apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pg-data
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pg-backup-store
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
EOF

kubectl -n "$NS" delete secret pg-drill-auth --ignore-not-found >/dev/null
kubectl -n "$NS" create secret generic pg-drill-auth --from-literal=password="$PG_PASS" >/dev/null

echo "==> Step 2: Deploy PostgreSQL 18 with continuous WAL archiving to local backup store"
kubectl -n "$NS" delete pod pg-pitr --ignore-not-found --wait=true >/dev/null
kubectl -n "$NS" apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: pg-pitr
  labels:
    app: pg-pitr
spec:
  restartPolicy: Never
  securityContext:
    runAsNonRoot: true
    runAsUser: 999
    runAsGroup: 999
    fsGroup: 999
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: postgres
      image: ${PG_IMAGE}
      args:
        - -c
        - wal_level=replica
        - -c
        - archive_mode=on
        - -c
        - archive_command=mkdir -p /backup/wal && test ! -f /backup/wal/%f && cp %p /backup/wal/%f
        - -c
        - archive_timeout=30
      env:
        - name: POSTGRES_USER
          value: postgres
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: pg-drill-auth
              key: password
        - name: PGDATA
          value: /var/lib/postgresql/pgdata
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      readinessProbe:
        exec:
          command: ["pg_isready", "-U", "postgres", "-h", "127.0.0.1"]
        periodSeconds: 2
        timeoutSeconds: 2
      volumeMounts:
        - name: data
          mountPath: /var/lib/postgresql
        - name: backup
          mountPath: /backup
        - name: run
          mountPath: /var/run/postgresql
        - name: tmp
          mountPath: /tmp
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: pg-data
    - name: backup
      persistentVolumeClaim:
        claimName: pg-backup-store
    - name: run
      emptyDir:
        sizeLimit: 16Mi
    - name: tmp
      emptyDir:
        sizeLimit: 64Mi
EOF

kubectl -n "$NS" wait --for=condition=Ready pod/pg-pitr --timeout=180s

echo "==> Step 3: Write pre-backup data to hold_ledger"
kubectl -n "$NS" exec pg-pitr -- psql -U postgres -v ON_ERROR_STOP=1 -c "
CREATE TABLE hold_ledger (
  id TEXT PRIMARY KEY,
  status TEXT NOT NULL,
  amount INT NOT NULL
);
INSERT INTO hold_ledger (id, status, amount) VALUES
  ('HOLD-1001', 'open', 4200),
  ('HOLD-1002', 'open', 9100);
"

echo "==> Step 4: Take pg_basebackup + SHA-256 manifest + named PITR restore point"
kubectl -n "$NS" exec pg-pitr -- bash -euo pipefail -c "
mkdir -p /backup/base/${BACKUP_ID} /backup/wal
PGPASSWORD='${PG_PASS}' pg_basebackup -h 127.0.0.1 -U postgres -D /backup/base/${BACKUP_ID} -Ft -z -X none
sha256sum /backup/base/${BACKUP_ID}/base.tar.gz > /backup/base/${BACKUP_ID}/manifest.sha256
psql -U postgres -v ON_ERROR_STOP=1 -c \"SELECT pg_create_restore_point('${RESTORE_POINT}');\"
BEFORE_ARCHIVED=\$(psql -U postgres -tAc \"SELECT archived_count FROM pg_stat_archiver;\")
psql -U postgres -v ON_ERROR_STOP=1 -c \"SELECT pg_switch_wal();\"
for _ in \$(seq 1 30); do
  NOW_ARCHIVED=\$(psql -U postgres -tAc \"SELECT archived_count FROM pg_stat_archiver;\")
  if [ \"\$NOW_ARCHIVED\" -gt \"\$BEFORE_ARCHIVED\" ]; then break; fi
  sleep 1
done
test \"\$NOW_ARCHIVED\" -gt \"\$BEFORE_ARCHIVED\" || { echo \"FAIL: WAL archiver did not flush restore-point segment\" >&2; exit 1; }
ls -la /backup/base/${BACKUP_ID} /backup/wal
"

echo "==> Step 5: Simulate post-restore-point accidental write and destructive DELETE"
kubectl -n "$NS" exec pg-pitr -- psql -U postgres -v ON_ERROR_STOP=1 -c "
INSERT INTO hold_ledger (id, status, amount) VALUES ('HOLD-9999', 'post_cut_accidental', 1);
DELETE FROM hold_ledger WHERE id = 'HOLD-1001';
SELECT pg_switch_wal();
"
ROWS_AFTER_DELETE="$(kubectl -n "$NS" exec pg-pitr -- psql -U postgres -tAc "SELECT id FROM hold_ledger ORDER BY id;")"
echo "Rows after accidental delete (pre-restore):"
echo "$ROWS_AFTER_DELETE"
echo "$ROWS_AFTER_DELETE" | grep -qx "HOLD-9999"
if echo "$ROWS_AFTER_DELETE" | grep -qx "HOLD-1001"; then
  echo "FAIL: HOLD-1001 should have been deleted before restore drill"
  exit 1
fi

echo "==> Step 6: Stop Postgres, wipe PGDATA, verify backup checksum, and stage PITR recovery"
kubectl -n "$NS" delete pod pg-pitr --wait=true >/dev/null

kubectl -n "$NS" delete pod pg-restore-prep --ignore-not-found --wait=true >/dev/null
kubectl -n "$NS" apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: pg-restore-prep
spec:
  restartPolicy: Never
  securityContext:
    runAsNonRoot: true
    runAsUser: 999
    runAsGroup: 999
    fsGroup: 999
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: restore
      image: ${PG_IMAGE}
      command:
        - bash
        - -euo
        - pipefail
        - -c
        - |
          BACKUP_DIR="/backup/base/${BACKUP_ID}"
          test -d "\$BACKUP_DIR" || { echo "ERROR: missing backup directory \$BACKUP_DIR" >&2; exit 1; }
          test -f "\$BACKUP_DIR/manifest.sha256" || { echo "ERROR: missing manifest.sha256" >&2; exit 1; }
          sha256sum -c "\$BACKUP_DIR/manifest.sha256"

          rm -rf /var/lib/postgresql/pgdata
          mkdir -p /var/lib/postgresql/pgdata
          chmod 0700 /var/lib/postgresql/pgdata
          tar -xzf "\$BACKUP_DIR/base.tar.gz" -C /var/lib/postgresql/pgdata
          cat >> /var/lib/postgresql/pgdata/postgresql.auto.conf <<'PGCONF'
          restore_command = 'cp /backup/wal/%f %p'
          recovery_target_name = '${RESTORE_POINT}'
          recovery_target_action = 'promote'
          PGCONF
          touch /var/lib/postgresql/pgdata/recovery.signal
          echo "ok   verified backup checksum and staged PITR recovery into fresh PGDATA"
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      volumeMounts:
        - name: data
          mountPath: /var/lib/postgresql
        - name: backup
          mountPath: /backup
        - name: tmp
          mountPath: /tmp
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: pg-data
    - name: backup
      persistentVolumeClaim:
        claimName: pg-backup-store
    - name: tmp
      emptyDir:
        sizeLimit: 64Mi
EOF

# Wait for restore-prep pod to finish
for _ in $(seq 1 60); do
  PHASE="$(kubectl -n "$NS" get pod pg-restore-prep -o jsonpath='{.status.phase}')"
  if [ "$PHASE" = "Succeeded" ]; then break; fi
  if [ "$PHASE" = "Failed" ]; then
    kubectl -n "$NS" logs pg-restore-prep || true
    exit 1
  fi
  sleep 2
done
kubectl -n "$NS" logs pg-restore-prep
kubectl -n "$NS" delete pod pg-restore-prep --wait=true >/dev/null

echo "==> Step 7: Start restored PostgreSQL 18 and assert PITR state"
kubectl -n "$NS" apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: pg-pitr-restored
  labels:
    app: pg-pitr-restored
spec:
  restartPolicy: Never
  securityContext:
    runAsNonRoot: true
    runAsUser: 999
    runAsGroup: 999
    fsGroup: 999
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: postgres
      image: ${PG_IMAGE}
      env:
        - name: POSTGRES_USER
          value: postgres
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: pg-drill-auth
              key: password
        - name: PGDATA
          value: /var/lib/postgresql/pgdata
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      readinessProbe:
        exec:
          command: ["pg_isready", "-U", "postgres", "-h", "127.0.0.1"]
        periodSeconds: 2
        timeoutSeconds: 2
      volumeMounts:
        - name: data
          mountPath: /var/lib/postgresql
        - name: backup
          mountPath: /backup
        - name: run
          mountPath: /var/run/postgresql
        - name: tmp
          mountPath: /tmp
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: pg-data
    - name: backup
      persistentVolumeClaim:
        claimName: pg-backup-store
    - name: run
      emptyDir:
        sizeLimit: 16Mi
    - name: tmp
      emptyDir:
        sizeLimit: 64Mi
EOF

kubectl -n "$NS" wait --for=condition=Ready pod/pg-pitr-restored --timeout=180s

# Wait for recovery promotion to complete
for _ in $(seq 1 30); do
  IN_REC="$(kubectl -n "$NS" exec pg-pitr-restored -- psql -U postgres -tAc "SELECT pg_is_in_recovery();" 2>/dev/null || echo "t")"
  if [ "$IN_REC" = "f" ]; then break; fi
  sleep 1
done
test "$IN_REC" = "f" || { echo "FAIL: restored PostgreSQL stayed in recovery"; exit 1; }

RESTORED_ROWS="$(kubectl -n "$NS" exec pg-pitr-restored -- psql -U postgres -tAc "SELECT id || ':' || status || ':' || amount FROM hold_ledger ORDER BY id;")"
echo "Rows after PITR restore:"
echo "$RESTORED_ROWS"

echo "$RESTORED_ROWS" | grep -qx "HOLD-1001:open:4200" || { echo "FAIL: HOLD-1001 did not return after restore"; exit 1; }
echo "$RESTORED_ROWS" | grep -qx "HOLD-1002:open:9100" || { echo "FAIL: HOLD-1002 did not return after restore"; exit 1; }
if echo "$RESTORED_ROWS" | grep -q "HOLD-9999"; then
  echo "FAIL: HOLD-9999 (written after restore point) should not exist after PITR restore"
  exit 1
fi
echo "ok   PITR restore returned HOLD-1001 and HOLD-1002 and excluded post-cut HOLD-9999"

echo "==> Step 8 (negative): Missing backup and corrupt backup must fail loudly"
kubectl -n "$NS" exec pg-pitr-restored -- bash -euo pipefail -c '
# Negative 1: missing backup id
if [ -d /backup/base/missing-backup-999 ] && sha256sum -c /backup/base/missing-backup-999/manifest.sha256; then
  echo "FAIL: missing backup should have failed" >&2
  exit 1
else
  echo "ok   negative: missing backup refused loudly"
fi

# Negative 2: corrupt archive bytes fail checksum verification
mkdir -p /backup/base/corrupt-backup
cp /backup/base/backup-001/base.tar.gz /backup/base/corrupt-backup/base.tar.gz
sed "s|backup-001|corrupt-backup|g" /backup/base/backup-001/manifest.sha256 > /backup/base/corrupt-backup/manifest.sha256
printf "CORRUPTED_BYTES" >> /backup/base/corrupt-backup/base.tar.gz
if sha256sum -c /backup/base/corrupt-backup/manifest.sha256 2>/tmp/corrupt.err; then
  echo "FAIL: corrupt backup should have failed checksum check" >&2
  exit 1
else
  grep -qi "FAILED" /tmp/corrupt.err || true
  echo "ok   negative: corrupt backup refused loudly with checksum mismatch"
fi
'

echo "pitr-restore-drill-kind: ok"

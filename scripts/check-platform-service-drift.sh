#!/usr/bin/env bash
# Drift and unvendoring verifier for the platform-service library chart (Row 14 / 1.1).
#
# Modes:
#   --vendored <dir>   Compare a vendored platform-service directory against canonical charts/platform-service.
#                      Fails on any added, removed, or modified file (ignoring VENDORED.md).
#   --oci <chart-dir>  Verify a consumer chart depends on platform-service via an oci:// repository,
#                      has no sibling vendored platform-service directory, and that its resolved
#                      charts/platform-service-*.tgz matches canonical charts/platform-service.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CANONICAL="$ROOT_DIR/charts/platform-service"

MODE="${1:-}"
TARGET="${2:-}"

if [[ -z "$MODE" || -z "$TARGET" ]]; then
  echo "Usage: $0 (--vendored <vendored-dir> | --oci <consumer-chart-dir>)" >&2
  exit 2
fi

if [[ ! -d "$CANONICAL" ]]; then
  echo "ERROR: canonical library chart not found at $CANONICAL" >&2
  exit 1
fi

case "$MODE" in
  --vendored)
    if [[ ! -d "$TARGET" ]]; then
      echo "ERROR: vendored directory does not exist: $TARGET" >&2
      exit 1
    fi
    if ! diff -ru -x VENDORED.md "$CANONICAL" "$TARGET"; then
      echo "ERROR: vendored platform-service at '$TARGET' drifted from canonical '$CANONICAL'" >&2
      exit 1
    fi
    echo "OK: vendored platform-service matches canonical chart"
    ;;

  --oci)
    CHART_YAML="$TARGET/Chart.yaml"
    if [[ ! -f "$CHART_YAML" ]]; then
      echo "ERROR: Chart.yaml not found at $CHART_YAML" >&2
      exit 1
    fi

    # Refuse any sibling vendored copy of platform-service.
    if [[ -d "$(dirname "$TARGET")/platform-service" ]]; then
      echo "ERROR: vendored sibling directory '$(dirname "$TARGET")/platform-service' must be removed" >&2
      exit 1
    fi

    # Refuse file:// dependency paths and require an oci:// repository for platform-service.
    if grep -Eq 'repository:[[:space:]]*"?file://' "$CHART_YAML"; then
      echo "ERROR: Chart.yaml still references a local file:// dependency instead of oci://" >&2
      exit 1
    fi
    if ! grep -Eq 'repository:[[:space:]]*"?oci://' "$CHART_YAML"; then
      echo "ERROR: Chart.yaml must declare an oci:// repository for platform-service" >&2
      exit 1
    fi

    # Verify the resolved dependency tarball matches canonical charts/platform-service with zero drift.
    shopt -s nullglob
    TGZ_LIST=("$TARGET"/charts/platform-service-*.tgz)
    shopt -u nullglob
    if [[ ${#TGZ_LIST[@]} -ne 1 ]]; then
      echo "ERROR: expected exactly one resolved charts/platform-service-*.tgz in $TARGET/charts (found ${#TGZ_LIST[@]})" >&2
      exit 1
    fi

    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    mkdir -p "$TMP_DIR/actual" "$TMP_DIR/expected" "$TMP_DIR/pkg"
    tar -xzf "${TGZ_LIST[0]}" -C "$TMP_DIR/actual"
    if [[ ! -d "$TMP_DIR/actual/platform-service" ]]; then
      echo "ERROR: archive ${TGZ_LIST[0]} does not contain platform-service/" >&2
      exit 1
    fi
    helm package "$CANONICAL" --destination "$TMP_DIR/pkg" >/dev/null
    tar -xzf "$TMP_DIR"/pkg/platform-service-*.tgz -C "$TMP_DIR/expected"
    if ! diff -ru -x VENDORED.md "$TMP_DIR/expected/platform-service" "$TMP_DIR/actual/platform-service"; then
      echo "ERROR: resolved OCI platform-service archive drifted from canonical '$CANONICAL'" >&2
      exit 1
    fi
    echo "OK: consumer chart '$TARGET' uses unvendored OCI platform-service with zero drift"
    ;;

  *)
    echo "Unknown mode: $MODE (expected --vendored or --oci)" >&2
    exit 2
    ;;
esac

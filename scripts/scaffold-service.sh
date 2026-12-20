#!/usr/bin/env bash
# Scaffold a golden-path service Helm chart consuming platform-service from an OCI registry (no vendored copy).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE_DIR="$ROOT_DIR/templates/golden-path-service"

SERVICE_NAME=""
REPO_NAME=""
OUT_DIR=""
ORG_PROFILE="release"
ORG_OWNER="platform-foundation"
CHART_REPO="oci://ghcr.io/platform-all-the-things/charts"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) SERVICE_NAME="$2"; shift 2 ;;
    --repo) REPO_NAME="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --profile) ORG_PROFILE="$2"; shift 2 ;;
    --owner) ORG_OWNER="$2"; shift 2 ;;
    --chart-repo) CHART_REPO="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$SERVICE_NAME" || -z "$OUT_DIR" ]]; then
  echo "Usage: $0 --name <service-name> --out <output-dir> [--repo <repo-name>] [--profile <profile>] [--owner <owner>] [--chart-repo <oci://...>]" >&2
  exit 2
fi

if [[ -z "$REPO_NAME" ]]; then
  REPO_NAME="${ORG_PROFILE}-app-${SERVICE_NAME}"
fi

if [[ ! "$CHART_REPO" =~ ^oci:// ]]; then
  echo "ERROR: --chart-repo must be an oci:// URL (refusing vendored/file path: $CHART_REPO)" >&2
  exit 1
fi

mkdir -p "$OUT_DIR/templates/tests"
cp "$TEMPLATE_DIR/templates/deployment.yaml" "$OUT_DIR/templates/deployment.yaml"
cp "$TEMPLATE_DIR/templates/service.yaml" "$OUT_DIR/templates/service.yaml"
cp "$TEMPLATE_DIR/templates/serviceaccount.yaml" "$OUT_DIR/templates/serviceaccount.yaml"
cp "$TEMPLATE_DIR/templates/tests/test-connection.yaml" "$OUT_DIR/templates/tests/test-connection.yaml"

render_file() {
  local src="$1" dst="$2"
  sed \
    -e "s|__SERVICE_NAME__|${SERVICE_NAME}|g" \
    -e "s|__REPO_NAME__|${REPO_NAME}|g" \
    -e "s|__ORG_PROFILE__|${ORG_PROFILE}|g" \
    -e "s|__ORG_OWNER__|${ORG_OWNER}|g" \
    -e "s|__CHART_REPO__|${CHART_REPO}|g" \
    "$src" > "$dst"
}

render_file "$TEMPLATE_DIR/Chart.yaml" "$OUT_DIR/Chart.yaml"
render_file "$TEMPLATE_DIR/values.yaml" "$OUT_DIR/values.yaml"

echo "Scaffolded unvendored golden-path chart '$SERVICE_NAME' at $OUT_DIR (dependency: $CHART_REPO)"

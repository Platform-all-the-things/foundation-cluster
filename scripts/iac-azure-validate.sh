#!/usr/bin/env bash
# Plan-only OpenTofu validation for foundation-cluster/iac/modules/azure.
# Runs without any cloud credentials and never runs apply.
set -euo pipefail
cd "$(dirname "$0")/.."

TMP_BASE="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_BASE"
}
trap cleanup EXIT

export TF_IN_AUTOMATION=1
export TF_PLUGIN_CACHE_DIR="$TMP_BASE/plugin-cache"
mkdir -p "$TF_PLUGIN_CACHE_DIR"

MODULE_DIR="iac/modules/azure"

echo "==> 1. Verify no static credentials exist in $MODULE_DIR"
if grep -REn '(credentials[[:space:]]*=|access_key[[:space:]]*=|secret_key[[:space:]]*=|client_secret[[:space:]]*=|administrator_password[[:space:]]*=)' "$MODULE_DIR"; then
  echo "FAIL: static provider credentials or password found in $MODULE_DIR"
  exit 1
fi
echo "ok   no static provider credentials in $MODULE_DIR"

echo "==> 2. Positive: tofu fmt -check -recursive $MODULE_DIR"
tofu fmt -check -recursive -diff "$MODULE_DIR"
echo "ok   tofu fmt -check passed"

echo "==> 3. Positive: tofu init -backend=false && tofu validate on $MODULE_DIR"
work="$TMP_BASE/data-azure"
mkdir -p "$work"
TF_DATA_DIR="$work" tofu -chdir="$MODULE_DIR" init -backend=false -input=false -no-color >/dev/null
TF_DATA_DIR="$work" tofu -chdir="$MODULE_DIR" validate -no-color
echo "ok   tofu validate $MODULE_DIR"

echo "==> 4. Mock-provider plan tests (positive plans + negative security guard refusals)"
TF_DATA_DIR="$work" tofu -chdir="$MODULE_DIR" test -no-color
echo "ok   tofu test $MODULE_DIR"

echo "iac-azure-validate: ok"

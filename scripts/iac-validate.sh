#!/usr/bin/env bash
# Plan-only OpenTofu validation for foundation-cluster/iac (capability row 5.1).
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

echo "==> 1. Verify no static credentials or apply directives exist in iac/"
if grep -REn '(credentials[[:space:]]*=|access_key[[:space:]]*=|secret_key[[:space:]]*=|client_secret[[:space:]]*=)' iac/; then
  echo "FAIL: static provider credentials reference found in iac/"
  exit 1
fi
echo "ok   no static provider credentials in iac/"

echo "==> 2. Positive: tofu fmt -check -recursive iac"
tofu fmt -check -recursive -diff iac
echo "ok   tofu fmt -check passed"

echo "==> 3. Negative: tofu fmt -check refuses unformatted HCL"
mkdir -p "$TMP_BASE/neg-fmt"
cat > "$TMP_BASE/neg-fmt/bad.tf" <<'EOF'
variable "x" {
type=string
default   =    "bad"
}
EOF
if tofu fmt -check "$TMP_BASE/neg-fmt" >/dev/null 2>&1; then
  echo "FAIL: tofu fmt -check accepted unformatted HCL"
  exit 1
fi
echo "ok   negative: tofu fmt -check refused unformatted HCL"

echo "==> 4. Positive: tofu init -backend=false && tofu validate on every module and stack"
for dir in iac/modules/managed-postgres iac/modules/object-storage iac/stacks/platform-data; do
  work="$TMP_BASE/data-$(echo "$dir" | tr '/' '_')"
  mkdir -p "$work"
  TF_DATA_DIR="$work" tofu -chdir="$dir" init -backend=false -input=false -no-color >/dev/null
  TF_DATA_DIR="$work" tofu -chdir="$dir" validate -no-color
  echo "ok   tofu validate $dir"
done

echo "==> 5. Negative: tofu validate refuses broken resource configuration"
mkdir -p "$TMP_BASE/neg-validate"
cat > "$TMP_BASE/neg-validate/main.tf" <<'EOF'
terraform {
  required_version = ">= 1.9.0, < 2.0.0"
}

resource "nonexistent_provider_thing" "broken" {
  unknown_attr = var.undefined_variable
}
EOF
if TF_DATA_DIR="$TMP_BASE/neg-validate-data" tofu -chdir="$TMP_BASE/neg-validate" validate -no-color >/dev/null 2>&1; then
  echo "FAIL: tofu validate accepted broken HCL"
  exit 1
fi
echo "ok   negative: tofu validate refused broken HCL"

echo "==> 6. Mock-provider plan tests (positive plans + negative security guard refusals)"
for dir in iac/modules/managed-postgres iac/modules/object-storage iac/stacks/platform-data; do
  work="$TMP_BASE/data-$(echo "$dir" | tr '/' '_')"
  TF_DATA_DIR="$work" tofu -chdir="$dir" test -no-color
  echo "ok   tofu test $dir"
done

echo "iac-validate: ok"

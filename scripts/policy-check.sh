#!/usr/bin/env bash
# Rego image-source policy. Needs helm and conftest (CONFTEST=path, default PATH).
#  1. rego unit tests
#  2. every rendered manifest: allowed registries, no :latest, no untagged images
#  3. charts we own: images pinned by digest
#  4. negatives: foreign registry, :latest and tag-only images are refused
# Usage: scripts/policy-check.sh [rendered-dir-for-third-party-charts]   (default dist/agent-layer)
set -euo pipefail
cd "$(dirname "$0")/.."
CT="${CONFTEST:-conftest}"; THIRD="${1:-dist/agent-layer}"
DATA=(--data policy/allowed-registries.json)
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

"$CT" verify --policy policy/rego
echo "ok   rego unit tests"

cp -r charts "$T/charts"   # dependency build writes into the chart, keep the work tree clean
for c in smoke-check shared-postgres backstage; do helm dependency build "$T/charts/$c" >/dev/null; done
mkdir "$T/out"
for c in smoke-check shared-postgres backstage; do
  helm template t "$T/charts/$c" -f adapters/local/values.yaml --set global.environment=local >"$T/out/$c.yaml"
done
"$CT" test "${DATA[@]}" --policy policy/rego --namespace main "$T"/out/*.yaml
echo "ok   own charts: registry allowlist"
"$CT" test "${DATA[@]}" --policy policy/rego --namespace pinned "$T"/out/*.yaml
echo "ok   own charts: digest pinned"
if [ -d "$THIRD" ] && ls "$THIRD"/*.yaml >/dev/null 2>&1; then
  "$CT" test "${DATA[@]}" --policy policy/rego --namespace main "$THIRD"/*.yaml
  echo "ok   agent layer: registry allowlist"
fi

for f in policy/fixtures/bad-*.yaml; do
  if "$CT" test "${DATA[@]}" --policy policy/rego --namespace main --no-fail "$f" >"$T/o" 2>&1 && grep -q "FAIL" "$T/o"; then echo "ok   refused $(basename "$f")"; else
    if [ "$(basename "$f")" = bad-tag-only.yaml ]; then
      if "$CT" test "${DATA[@]}" --policy policy/rego --namespace pinned "$f" >/dev/null 2>&1; then echo "FAIL $f was accepted by the digest policy"; exit 1; fi
      echo "ok   refused $(basename "$f") (digest policy)"
    else echo "FAIL $f was accepted"; cat "$T/o"; exit 1; fi
  fi
done
echo "policy-check: ok"

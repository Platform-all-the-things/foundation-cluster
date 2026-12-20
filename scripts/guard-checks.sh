#!/usr/bin/env bash
# Negative checks: the guards in the platform-service library and cloud-adapter chart
# must refuse each of these. Run after helm dependency build.
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0
helm dependency build charts/smoke-check >/dev/null
# Negative checks: the guards in the library must refuse these.
expect_fail() {
  local why="$1"; shift
  if helm template neg charts/smoke-check "$@" >/dev/null 2>&1; then echo "FAIL guard     $why (rendered, should be refused)"; fail=1
  else echo "ok   guard     $why"; fi
}
expect_fail "no adapter file"            -f charts/smoke-check/values-local.yaml
expect_fail "no environment"             -f adapters/local/values.yaml
expect_fail "latest tag"                 -f adapters/local/values.yaml -f charts/smoke-check/values-local.yaml --set image.tag=latest
expect_fail "unpinned image"             -f adapters/local/values.yaml -f charts/smoke-check/values-local.yaml --set image.digest=
expect_fail "sandbox to staging"         -f adapters/gke/values.yaml -f charts/smoke-check/values-staging.yaml --set global.org.profile=sandbox
expect_fail "open LB without allowlist"  -f adapters/gke/values.yaml -f charts/smoke-check/values-staging.yaml --set service.type=LoadBalancer --set service.internal=false
if helm template neg charts/cloud-adapter -f adapters/local/values.yaml --set "namespaces[0].name=Bad_Name" --set "namespaces[0].owner=x" >/dev/null 2>&1; then echo "FAIL guard     bad namespace name"; fail=1; else echo "ok   guard     bad namespace name"; fi
helm dependency build charts/shared-postgres >/dev/null
pg_fail() {
  local why="$1"; shift
  if helm template neg charts/shared-postgres -f adapters/local/values.yaml -f charts/shared-postgres/values-local.yaml "$@" >/dev/null 2>&1; then echo "FAIL guard     $why (rendered, should be refused)"; fail=1
  else echo "ok   guard     $why"; fi
}
pg_fail "postgres: bad database name"     --set 'databases[0].name=Bad-Name'
pg_fail "postgres: unpinned image"        --set image.digest=
pg_fail "postgres: latest tag"            --set image.tag=latest
pg_fail "postgres: no owner login"        --set 'databases[0].owner=null'
echo "guard-checks: $([ $fail = 0 ] && echo ok || echo FAIL)"
exit $fail

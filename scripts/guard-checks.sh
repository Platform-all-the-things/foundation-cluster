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
# Client config is input: the core has no owner or namespace list of its own.
if helm template neg charts/smoke-check -f adapters/local/values.yaml -f charts/smoke-check/values-local.yaml --set global.org.owner= >/dev/null 2>&1; then echo "FAIL guard     core chart rendered without an org owner"; fail=1; else echo "ok   guard     no org owner is refused"; fi
if helm template neg charts/cloud-adapter -f adapters/local/values.yaml --set global.org.owner= >/dev/null 2>&1; then echo "FAIL guard     cloud-adapter rendered without an org owner"; fail=1; else echo "ok   guard     cloud-adapter without owner is refused"; fi
if helm template neg charts/cloud-adapter --set global.cloud.provider=local --set global.cloud.region=local --set global.org.owner=acme >/dev/null 2>&1; then echo "FAIL guard     cloud-adapter rendered without namespaces"; fail=1; else echo "ok   guard     no namespace list is refused"; fi
if helm template neg charts/cloud-adapter -f clients/sample/adapters/local/values.yaml | grep -q "name: acme-\|org.owner: acme-orders"; then echo "ok   render    sample client namespaces and owner reach the cluster resources"; else echo "FAIL render    sample client config not applied"; fail=1; fi
python3 - <<'PY' || fail=1
import yaml
lists = {p: yaml.safe_load(open(f"adapters/{p}/values.yaml"))["namespaces"] for p in ("local", "gke", "aks", "eks")}
owners = {p: yaml.safe_load(open(f"adapters/{p}/values.yaml"))["global"]["org"]["owner"] for p in lists}
bad = [p for p in lists if lists[p] != lists["local"] or owners[p] != owners["local"]]
print("ok   drift     all adapters carry the same namespaces and owner" if not bad else f"FAIL drift     adapters differ from local: {bad}")
raise SystemExit(1 if bad else 0)
PY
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
# Managed database rules (production must not use the in-cluster PostgreSQL).
pg_prod_fail() {
  local why="$1"; shift
  if helm template neg charts/shared-postgres -f adapters/gke/values.yaml -f charts/shared-postgres/values-production.yaml "$@" >/dev/null 2>&1; then echo "FAIL guard     $why (rendered, should be refused)"; fail=1
  else echo "ok   guard     $why"; fi
}
pg_prod_fail "postgres: production in-cluster"        --set mode=in-cluster
pg_prod_fail "postgres: external without sslmode"     --set external.sslmode=disable
pg_prod_fail "postgres: external without host"        --set global.cloud.database.host=
pg_prod_fail "postgres: external, no admin, no creds" --set external.adminSecret.name=
pg_prod_fail "postgres: unknown mode"                 --set mode=sidecar
if helm template ok charts/shared-postgres -f adapters/gke/values.yaml -f charts/shared-postgres/values-production.yaml | grep -q "kind: StatefulSet"; then echo "FAIL guard     external mode rendered a StatefulSet"; fail=1; else echo "ok   guard     external mode renders no StatefulSet"; fi
if helm template ok charts/shared-postgres -f adapters/gke/values.yaml -f charts/shared-postgres/values-production.yaml | grep -q "sslmode=require"; then echo "ok   guard     external connection strings require TLS"; else echo "FAIL guard     external connection strings lack sslmode=require"; fail=1; fi
# Network baseline: default deny cannot be switched off above local.
nb_fail() {
  local why="$1"; shift
  if helm template neg charts/network-baseline "$@" >/dev/null 2>&1; then echo "FAIL guard     $why (rendered, should be refused)"; fail=1
  else echo "ok   guard     $why"; fi
}
nb_fail "netpol: production without egress deny"  --set global.environment=production --set defaultDeny.egress=false
nb_fail "netpol: staging without ingress deny"    --set global.environment=staging --set defaultDeny.ingress=false
nb_fail "netpol: allow rule without a port"       --set global.environment=local --set 'allows[0].name=x' --set 'allows[0].server.a=b' --set 'allows[0].client.a=c'
if helm template ok charts/network-baseline --set global.environment=local --set defaultDeny.egress=false >/dev/null 2>&1; then echo "ok   guard     netpol: local may relax default deny"; else echo "FAIL guard     netpol: local relax refused"; fail=1; fi
# secret-sync: every cloud provider renders its own store type; the fake store never reaches staging or production.
ss_ok() {
  local why="$1" provider="$2" grep_for="$3" env="$4"
  if helm template ok charts/secret-sync -f "adapters/$provider/values.yaml" -f "charts/secret-sync/values-$env.yaml" --set enabled=true 2>/dev/null | grep -q "$grep_for"; then echo "ok   guard     $why"; else echo "FAIL guard     $why"; fail=1; fi
}
ss_ok "secret-sync: gke production uses gcpsm"     gke   "gcpsm:"    production
ss_ok "secret-sync: aks production uses azurekv"   aks   "azurekv:"  production
ss_ok "secret-sync: eks staging uses aws"          eks   "aws:"      staging
ss_ok "secret-sync: local uses the fake store"     local "fake:"     local
if helm template neg charts/secret-sync -f adapters/gke/values.yaml -f charts/secret-sync/values-production.yaml --set enabled=true --set 'store.fake.data[0].key=a' --set 'store.fake.data[0].value=b' >/dev/null 2>&1; then echo "FAIL guard     secret-sync: fake data in production rendered"; fail=1; else echo "ok   guard     secret-sync: fake data refused in production"; fi
if helm template neg charts/secret-sync -f adapters/gke/values.yaml --set global.environment=local --set enabled=true --set store.gcp.projectId= >/dev/null 2>&1; then echo "FAIL guard     secret-sync: gke without a project rendered"; fail=1; else echo "ok   guard     secret-sync: gke needs a project id"; fi
if helm template neg charts/endpoint-registry -f adapters/gke/values.yaml --set global.environment=production --set 'endpoints.bad.url=http://plain.example' --set 'endpoints.bad.owner=x' >/dev/null 2>&1; then echo "FAIL guard     endpoint-registry: plain http in production rendered"; fail=1; else echo "ok   guard     endpoint-registry: plain http refused in production"; fi
helm dependency build charts/backstage >/dev/null
if helm template neg charts/backstage -f adapters/local/values.yaml -f charts/backstage/values-local.yaml --set image.digest= >/dev/null 2>&1; then echo "FAIL guard     backstage: unpinned image rendered"; fail=1; else echo "ok   guard     backstage: unpinned image refused"; fi
if helm template neg charts/backstage -f adapters/local/values.yaml -f charts/backstage/values-local.yaml --set image.tag=latest >/dev/null 2>&1; then echo "FAIL guard     backstage: latest tag rendered"; fail=1; else echo "ok   guard     backstage: latest tag refused"; fi
echo "guard-checks: $([ $fail = 0 ] && echo ok || echo FAIL)"
exit $fail

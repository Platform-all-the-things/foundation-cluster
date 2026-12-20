#!/usr/bin/env bash
# Re-renders every pinned upstream chart with the spike values (no cluster needed). Needs helm and network.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
helm repo add spiffe https://spiffe.github.io/helm-charts-hardened/ >/dev/null 2>&1 || true
helm repo update spiffe >/dev/null
r() { printf '%-22s' "$1"; shift; helm template "$@" >"$tmp/out.yaml" 2>"$tmp/err.txt" || { echo FAIL; cat "$tmp/err.txt"; return 1; }
  echo "ok ($(grep -c -E '^kind:|^\{"apiVersion"' "$tmp/out.yaml") objects)"; }
r agentgateway-crds ag-crds oci://cr.agentgateway.dev/charts/agentgateway-crds --version v1.8.1
r agentgateway      ag oci://cr.agentgateway.dev/charts/agentgateway --version v1.8.1 -n agentgateway-system -f values/agentgateway.yaml
r kagent-crds       kc oci://ghcr.io/kagent-dev/kagent/helm/kagent-crds --version 1.1.0
r kagent            kg oci://ghcr.io/kagent-dev/kagent/helm/kagent --version 1.1.0 -n kagent -f values/kagent.yaml
r agentregistry     ar oci://ghcr.io/agentregistry-dev/agentregistry/charts/agentregistry --version 0.5.0 -n agentregistry -f values/agentregistry.yaml
r spire-crds        sc spiffe/spire-crds --version 0.6.1
r spire             sp spiffe/spire --version 0.31.1 -n spire-mgmt -f values/spire.yaml

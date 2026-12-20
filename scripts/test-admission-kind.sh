#!/usr/bin/env bash
# Admission policy on a live cluster: Gatekeeper enforcing the image-source Rego (allowed registries,
# no :latest or untagged, digest pins) on namespaces labelled image-policy=enforce.
# Needs kind, helm, kubectl and python3. Gatekeeper chart 3.24.0 is pulled and its sha256 verified.
set -euo pipefail
cd "$(dirname "$0")/.."
CHART_VERSION=3.24.0
CHART_SHA=f27fd9b217c8f6743418acbd9f6d5e9940c8f4d56791370b627e7cc71966c28b
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
GOOD="docker.io/nginxinc/nginx-unprivileged:1.29-alpine@sha256:0c79d56aee561a1d81c63f00eee5fb5fe29279560cdc55e91425133104c7fbe6"
ZERO="sha256:0000000000000000000000000000000000000000000000000000000000000000"
die() { echo "FAIL $*"; kubectl get constrainttemplates,k8sallowedimages 2>&1 | head; exit 1; }

helm repo add gatekeeper https://open-policy-agent.github.io/gatekeeper/charts >/dev/null
helm pull gatekeeper/gatekeeper --version "$CHART_VERSION" -d "$T"
echo "$CHART_SHA  $T/gatekeeper-$CHART_VERSION.tgz" | sha256sum -c -
helm install gatekeeper "$T/gatekeeper-$CHART_VERSION.tgz" -n gatekeeper-system --create-namespace --wait --timeout 5m
kubectl -n gatekeeper-system rollout status deploy/gatekeeper-controller-manager --timeout=180s

kubectl apply -f admission/gatekeeper/template-allowed-images.yaml
for i in $(seq 1 60); do kubectl get crd k8sallowedimages.constraints.gatekeeper.sh >/dev/null 2>&1 && break; sleep 2; done
python3 - >"$T/constraint.yaml" <<'PY'
import json
regs = json.load(open("policy/allowed-registries.json"))["allowed_registries"]
print(open("admission/gatekeeper/constraint.yaml.tpl").read().replace("@REGISTRIES@", json.dumps(regs)))
PY
# The constraint kind can take a few seconds to be served after its CRD appears.
for i in $(seq 1 30); do kubectl apply -f "$T/constraint.yaml" >/dev/null 2>&1 && break; sleep 3; done
kubectl apply -f "$T/constraint.yaml"
sleep 15   # let the webhook pick up the new constraint

kubectl create ns enforced; kubectl label ns enforced image-policy=enforce
kubectl create ns unenforced

pod() { # name image [initImage]
  local init=""
  [ -n "${3:-}" ] && init="  initContainers: [{name: init, image: \"$3\", command: [\"true\"]}]"
  cat <<EOF
apiVersion: v1
kind: Pod
metadata: {name: $1}
spec:
$init
  containers: [{name: c, image: "$2", command: ["sleep", "60"]}]
EOF
}
expect_denied() { # why name image [initImage] ; stdout of apply must carry the policy message
  local why="$1" name="$2"; shift 2
  if out=$(pod "$name" "$@" | kubectl apply -n enforced -f - 2>&1); then die "$why was admitted: $out"; fi
  echo "$out" | grep -q "admission webhook \"validation.gatekeeper.sh\" denied" || die "$why refused, but not by Gatekeeper: $out"
  echo "ok   denied  $why"
}

pod ok-pod "$GOOD" | kubectl apply -n enforced -f - >/dev/null || die "allowed pod was refused"
echo "ok   admitted allowed registry, digest pinned"
expect_denied "foreign registry"            bad-registry "evil.example.com/app:1.0@$ZERO"
expect_denied "allowed registry, tag only"  bad-tag "docker.io/nginxinc/nginx-unprivileged:1.29-alpine"
expect_denied ":latest"                     bad-latest "ghcr.io/org/app:latest"
expect_denied "untagged"                    bad-untagged "ghcr.io/org/app"
expect_denied "foreign init container"      bad-init "$GOOD" "evil.example.com/init:1@$ZERO"

pod other-ns "evil.example.com/app:1.0" | kubectl apply -n unenforced -f - >/dev/null || die "pod in an unlabelled namespace was refused (scope too wide)"
echo "ok   unlabelled namespace not enforced"
echo "admission-kind test: ok"

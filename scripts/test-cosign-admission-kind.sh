#!/usr/bin/env bash
# Admission-time signature and attestation check on a live cluster: Kyverno verifyImages against an
# in-cluster registry, key-based cosign, no public transparency log. Needs kind, helm, kubectl, docker,
# cosign (COSIGN env, default from PATH) and python3. Kyverno chart 3.9.2 is pulled and its sha256 verified.
set -euo pipefail
cd "$(dirname "$0")/.."
CHART_VERSION=3.9.2
CHART_SHA=f6fe7184544d5e2ee33a77808c09e67aa603ce6560cc197038fde31d727c861e
COSIGN="${COSIGN:-cosign}"
REG_IN="registry.registry.svc.cluster.local:5000"
T="$(mktemp -d)"; PF=""; trap 'rm -rf "$T"; [ -n "$PF" ] && kill "$PF" 2>/dev/null || true' EXIT
die() { echo "FAIL $*"; kubectl get clusterpolicy 2>&1 | head; exit 1; }
SBOM_TYPE=cyclonedx
AIBOM_TYPE=https://platform-all-the-things.dev/ai-bom/v1

# 1. Registry in the cluster, reachable from this host on localhost:5000.
kubectl create ns registry
kubectl -n registry create deployment registry --image=registry:2 --port=5000
kubectl -n registry expose deployment registry --port=5000
kubectl -n registry rollout status deploy/registry --timeout=120s
kubectl -n registry port-forward svc/registry 5000:5000 >/dev/null 2>&1 & PF=$!
for i in $(seq 1 30); do curl -fs http://localhost:5000/v2/ >/dev/null && break; sleep 2; done

# 2. Kyverno, told it may talk plain http to the test registry.
helm repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null
helm pull kyverno/kyverno --version "$CHART_VERSION" -d "$T"
echo "$CHART_SHA  $T/kyverno-$CHART_VERSION.tgz" | sha256sum -c -
helm install kyverno "$T/kyverno-$CHART_VERSION.tgz" -n kyverno --create-namespace --wait --timeout 8m \
  --set features.registryClient.allowInsecure=true
kubectl -n kyverno rollout status deploy/kyverno-admission-controller --timeout=180s

# 3. Images: four distinct ones, so a signature on one says nothing about another.
(cd "$T" && "$COSIGN" generate-key-pair >/dev/null 2>&1 && mv cosign.key a.key && mv cosign.pub a.pub && "$COSIGN" generate-key-pair >/dev/null 2>&1 && mv cosign.key b.key && mv cosign.pub b.pub)
export COSIGN_PASSWORD=""
docker pull -q alpine:3.22 >/dev/null
digest_of() { docker inspect --format '{{index .RepoDigests 0}}' "$1" | sed 's/.*@//'; }
build_push() { # name -> prints digest
  printf 'FROM alpine:3.22\nLABEL test=%s\n' "$1" | docker build -q -t "localhost:5000/hold-desk/$1:ci" - >/dev/null
  docker push -q "localhost:5000/hold-desk/$1:ci" >/dev/null
  digest_of "localhost:5000/hold-desk/$1:ci"
}
printf '{"bomFormat":"CycloneDX","specVersion":"1.6","components":[]}' > "$T/sbom.json"
printf '{"bomFormat":"CycloneDX","specVersion":"1.6","metadata":{"component":{"name":"ai-bom-test"}}}' > "$T/aibom.json"
D_GOOD=$(build_push good); D_UNSIGNED=$(build_push unsigned); D_OTHERKEY=$(build_push otherkey); D_NOAIBOM=$(build_push noaibom)
sign() { "$COSIGN" sign --yes --key "$T/$1.key" --tlog-upload=false "localhost:5000/hold-desk/$2@$3" >/dev/null 2>&1; }
attest() { "$COSIGN" attest --yes --key "$T/$1.key" --tlog-upload=false --type "$4" --predicate "$5" "localhost:5000/hold-desk/$2@$3" >/dev/null 2>&1; }
sign a good "$D_GOOD";      attest a good "$D_GOOD" "$SBOM_TYPE" "$T/sbom.json";  attest a good "$D_GOOD" "$AIBOM_TYPE" "$T/aibom.json"
sign b otherkey "$D_OTHERKEY"; attest b otherkey "$D_OTHERKEY" "$SBOM_TYPE" "$T/sbom.json"; attest b otherkey "$D_OTHERKEY" "$AIBOM_TYPE" "$T/aibom.json"
sign a noaibom "$D_NOAIBOM"; attest a noaibom "$D_NOAIBOM" "$SBOM_TYPE" "$T/sbom.json"
echo "ok   images pushed, signed and attested as intended"

# 4. Policy with the release public key.
python3 - "$T/a.pub" "$REG_IN" >"$T/policy.yaml" <<'PY'
import sys
pub = open(sys.argv[1]).read().strip().splitlines()
tpl = open("admission/kyverno/verify-images.yaml.tpl").read()
out, prev = [], ""
for line in tpl.splitlines():
    if line.strip() == "@PUBKEY@":   # block scalar content: two spaces deeper than the `publicKeys: |-` line
        indent = " " * (len(prev) - len(prev.lstrip()) + 2)
        out.extend(indent + l for l in pub)
    else:
        out.append(line.replace("@REGISTRY@", sys.argv[2]))
        prev = line
print("\n".join(out))
PY
kubectl apply -f "$T/policy.yaml"
kubectl wait --for=condition=Ready clusterpolicy/verify-release-images --timeout=120s
sleep 10

kubectl create ns enforced; kubectl label ns enforced image-signature=enforce
kubectl create ns unenforced
pod() { printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: %s}\nspec:\n  containers: [{name: c, image: "%s", command: ["sleep","60"]}]\n' "$1" "$2"; }
expect_denied() { # why name digest
  local out
  if out=$(pod "$2" "$REG_IN/hold-desk/$2@$3" | kubectl apply -n enforced -f - 2>&1); then die "$1 was admitted: $out"; fi
  echo "$out" | grep -qi "kyverno\|verif" || die "$1 refused, but not by the image verification: $out"
  echo "ok   denied  $1"
}
out=$(pod good "$REG_IN/hold-desk/good@$D_GOOD" | kubectl apply -n enforced -f - 2>&1) || die "signed and attested image was refused: $out"
echo "ok   admitted signed image with SBOM and AI-BOM attestations"
expect_denied "unsigned image"                      unsigned  "$D_UNSIGNED"
expect_denied "image signed by another key"         otherkey  "$D_OTHERKEY"
expect_denied "signed image without AI-BOM attestation" noaibom "$D_NOAIBOM"
pod other-ns "$REG_IN/hold-desk/unsigned@$D_UNSIGNED" | kubectl apply -n unenforced -f - >/dev/null || die "pod in an unlabelled namespace was refused (scope too wide)"
echo "ok   unlabelled namespace not enforced"
echo "cosign-admission-kind test: ok"

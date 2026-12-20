#!/usr/bin/env bash
# Negative and positive tests for scripts/verify-chart-promotion.sh on a local registry (no cluster needed):
# a signed + provenance-attested chart passes; unsigned, wrong-key, missing-provenance and tag-only references are refused.
set -euo pipefail
cd "$(dirname "$0")/.."
T="$(mktemp -d)"; export COSIGN_PASSWORD=""
trap 'docker rm -f chart-reg >/dev/null 2>&1 || true; rm -rf "$T"' EXIT
ok()  { echo "ok   $1"; }
die() { echo "FAIL $1"; exit 1; }
docker run -d --rm --name chart-reg -p 5000:5000 registry:2 >/dev/null
for i in $(seq 1 30); do curl -fs http://localhost:5000/v2/ >/dev/null 2>&1 && break; sleep 1; done
(cd "$T" && cosign generate-key-pair >/dev/null 2>&1 && mv cosign.key a.key && mv cosign.pub a.pub && cosign generate-key-pair >/dev/null 2>&1 && mv cosign.key b.key && mv cosign.pub b.pub)
export COSIGN_EXTRA="--allow-insecure-registry"
push_chart() { # name -> digest ref
  local d="$T/c-$1"; mkdir -p "$d"
  printf 'apiVersion: v2\nname: %s\nversion: 0.1.0\n' "$1" >"$d/Chart.yaml"
  helm package "$d" -d "$T" >/dev/null
  helm push "$T/$1-0.1.0.tgz" oci://localhost:5000/charts --plain-http 2>&1 | sed -n 's/^Digest: //p'
}
printf '{"buildType":"https://example.invalid/build/v1","builder":{"id":"https://example.invalid/builder"}}' >"$T/prov.json"
sign()   { cosign sign --yes --key "$T/$1.key" --tlog-upload=false --allow-insecure-registry "localhost:5000/charts/$2@$3" >/dev/null 2>&1; }
attest() { cosign attest --yes --key "$T/$1.key" --tlog-upload=false --allow-insecure-registry --type https://slsa.dev/provenance/v1 --predicate "$T/prov.json" "localhost:5000/charts/$2@$3" >/dev/null 2>&1; }
D_GOOD=$(push_chart good); D_UNSIGNED=$(push_chart unsigned); D_OTHER=$(push_chart otherkey); D_NOPROV=$(push_chart noprov)
[ -n "$D_GOOD" ] && [ -n "$D_UNSIGNED" ] && [ -n "$D_OTHER" ] && [ -n "$D_NOPROV" ] || die "could not push the test charts"
sign a good "$D_GOOD"; attest a good "$D_GOOD"
sign b otherkey "$D_OTHER"; attest b otherkey "$D_OTHER"
sign a noprov "$D_NOPROV"
ok "charts pushed, signed and attested as intended"
gate() { scripts/verify-chart-promotion.sh --key "$T/a.pub" "$@"; }
out="$(gate "localhost:5000/charts/good@$D_GOOD")" || { echo "$out"; die "the good chart was refused"; }
ok "signed + provenance-attested chart passes the gate"
refuse() { # label ref
  if out="$(gate "$2" 2>&1)"; then echo "$out"; die "$1 was NOT refused"; fi
  echo "$out" | grep -q "REFUSED" || die "$1: no refusal message"
  ok "$1 refused"
}
refuse "unsigned chart" "localhost:5000/charts/unsigned@$D_UNSIGNED"
refuse "chart signed by another key" "localhost:5000/charts/otherkey@$D_OTHER"
refuse "chart without provenance attestation" "localhost:5000/charts/noprov@$D_NOPROV"
refuse "tag-only reference" "localhost:5000/charts/good:0.1.0"
if gate "localhost:5000/charts/good@$D_GOOD" "localhost:5000/charts/unsigned@$D_UNSIGNED" >/dev/null 2>&1; then die "a release set with one unsigned chart was promoted"; fi
ok "a release set with one unsigned chart is refused as a whole"
if scripts/verify-chart-promotion.sh "localhost:5000/charts/good@$D_GOOD" >/dev/null 2>&1; then die "no key or identity was accepted"; fi
ok "no key or identity configured is refused"
echo "chart-promotion test: ok"

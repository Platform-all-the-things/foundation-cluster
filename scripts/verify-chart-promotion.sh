#!/usr/bin/env bash
# Promotion gate for Helm charts: every chart in a release set must be referenced by digest, carry a valid cosign
# signature and a provenance attestation, or the promotion is refused (exit 1).
#
#   verify-chart-promotion.sh --key cosign.pub CHART_REF...                (key mode)
#   verify-chart-promotion.sh --identity-regexp RE --issuer URL CHART_REF...   (keyless mode)
#
# CHART_REF is HOST/PATH@sha256:DIGEST (no oci:// prefix, no tags: a tag can move). PROVENANCE_TYPE overrides
# the attestation type (default https://slsa.dev/provenance/v1). COSIGN_EXTRA adds cosign flags (for a plain-http test registry).
set -uo pipefail
KEY=""; IDENT=""; ISSUER=""; refs=()
while [ $# -gt 0 ]; do
  case "$1" in
    --key) KEY="$2"; shift 2 ;;
    --identity-regexp) IDENT="$2"; shift 2 ;;
    --issuer) ISSUER="$2"; shift 2 ;;
    *) refs+=("$1"); shift ;;
  esac
done
PROV="${PROVENANCE_TYPE:-https://slsa.dev/provenance/v1}"
[ "${#refs[@]}" -gt 0 ] || { echo "REFUSED no charts given"; exit 1; }
if [ -n "$KEY" ]; then mode=(--key "$KEY" --insecure-ignore-tlog=true)
elif [ -n "$IDENT" ] && [ -n "$ISSUER" ]; then mode=(--certificate-identity-regexp "$IDENT" --certificate-oidc-issuer "$ISSUER")
else echo "REFUSED need --key, or --identity-regexp with --issuer"; exit 1; fi
# shellcheck disable=SC2206
extra=(${COSIGN_EXTRA:-})
bad=0
for ref in "${refs[@]}"; do
  if ! [[ "$ref" =~ ^[a-z0-9.:/_-]+@sha256:[0-9a-f]{64}$ ]]; then echo "REFUSED $ref: not a digest reference (HOST/PATH@sha256:...)"; bad=1; continue; fi
  if ! cosign verify "${mode[@]}" "${extra[@]}" "$ref" >/dev/null 2>&1; then echo "REFUSED $ref: no valid signature"; bad=1; continue; fi
  if ! cosign verify-attestation "${mode[@]}" "${extra[@]}" --type "$PROV" "$ref" >/dev/null 2>&1; then echo "REFUSED $ref: no valid provenance attestation ($PROV)"; bad=1; continue; fi
  echo "ok   $ref: signed, provenance attested"
done
[ "$bad" = 0 ] && echo "promotion gate: all charts verified" || echo "promotion gate: REFUSED"
exit "$bad"

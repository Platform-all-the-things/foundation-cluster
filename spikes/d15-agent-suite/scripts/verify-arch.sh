#!/usr/bin/env bash
# Spike tooling only (no docker/crane needed): for each image ref, print the index digest and
# whether linux/amd64 and linux/arm64 manifests exist. Needs curl and jq. Anonymous pulls only.
# Usage: verify-arch.sh <image-ref>...     (ref: host/path:tag or host/path:tag@sha256:...)
set -u
ACCEPT='application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json'

check() {
  local ref="$1" base="${1%%@*}" digest="" tag="latest" host path want hdr tok realm svc url body archs dg a64="NO" x64="NO"
  [[ "$1" == *@* ]] && digest="${1#*@}"
  host="${base%%/*}"
  if [[ "$host" != *.* && "$host" != *:* && "$host" != localhost ]]; then host="registry-1.docker.io"; path="$base"; else path="${base#*/}"; fi
  [[ "$host" == "docker.io" ]] && host="registry-1.docker.io"
  [[ "$host" == "registry-1.docker.io" && "$path" != */* ]] && path="library/$path"
  if [[ "$path" == *:* ]]; then tag="${path##*:}"; path="${path%:*}"; fi
  want="${digest:-$tag}"
  url="https://$host/v2/$path/manifests/$want"
  hdr=$(curl -sS -D - -o /dev/null -H "Accept: $ACCEPT" "$url" | tr -d '\r')
  tok=""
  if grep -qi '^www-authenticate: bearer' <<<"$hdr"; then
    realm=$(grep -i '^www-authenticate' <<<"$hdr" | sed -n 's/.*realm="\([^"]*\)".*/\1/p')
    svc=$(grep -i '^www-authenticate' <<<"$hdr" | sed -n 's/.*service="\([^"]*\)".*/\1/p')
    tok=$(curl -sS "$realm?service=$svc&scope=repository:$path:pull" | jq -r '.token // .access_token')
  fi
  if [[ -n "$tok" ]]; then
    hdr=$(curl -sSL -D - -o /dev/null -H "Authorization: Bearer $tok" -H "Accept: $ACCEPT" "$url" | tr -d '\r')
    body=$(curl -sSL -H "Authorization: Bearer $tok" -H "Accept: $ACCEPT" "$url")
  else
    body=$(curl -sSL -H "Accept: $ACCEPT" "$url")
  fi
  dg=$(grep -i '^docker-content-digest:' <<<"$hdr" | tail -1 | awk '{print $2}')
  archs=$(jq -r 'if .manifests then [.manifests[]|select(.platform.os=="linux")|.platform.architecture]|unique|join(",") elif .config then "single-manifest(no-platform-info)" else "ERR:"+(.errors[0].code//"unknown") end' <<<"$body" 2>/dev/null || echo "ERR:parse")
  [[ ",$archs," == *,arm64,* ]] && a64="yes"; [[ ",$archs," == *,amd64,* ]] && x64="yes"
  printf '%s\tamd64=%s\tarm64=%s\t%s\n' "$ref" "$x64" "$a64" "${dg:-no-digest}"
}
for r in "$@"; do check "$r"; done

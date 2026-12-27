#!/usr/bin/env bash
# Agent layer release set (releases/agent-layer/release-set.yaml).
#   verify   pull every pinned chart, check its digest, lint and render it with our values (needs network, no cluster)
#   render   same as verify but also writes the rendered manifests to dist/agent-layer/
#   install  install the set in order on the current kube context (local kind first); needs kubectl
# Env: PROVIDER (local|gke|aks|eks, default local), ENVIRONMENT (default local), SKIP_SHARED_POSTGRES=1
set -euo pipefail
cd "$(dirname "$0")/.."
cmd="${1:-verify}"
PROVIDER="${PROVIDER:-local}"; ENVIRONMENT="${ENVIRONMENT:-local}"; export ENVIRONMENT
SET=releases/agent-layer/release-set.yaml
OUT=dist/agent-layer; mkdir -p "$OUT"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
adapter=(-f "adapters/$PROVIDER/values.yaml")

# One tab-separated line per step: name kind chart version digest namespace url sha256 file values group repo
steps() {
  python3 - "$SET" <<'PY'
import json, os, sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
ns = d["namespaces"]
for s in d["steps"]:
    s = {**s, **(s.get("overrides", {}).get(os.environ.get("ENVIRONMENT", "local"), {}))}
    f = [s["name"], s["kind"], s.get("chart", "-"), s.get("version", "-"), s.get("digest", "-"),
         ns.get(s.get("namespace", ""), "-"), s.get("url", "-"), s.get("sha256", "-"), s.get("file", "-"),
         ",".join(s.get("values", [])) or "-", s.get("group", "-"), s.get("repo", "-"),
         json.dumps({"secrets": [{**x, "namespace": ns[x["namespace"]]} for x in s.get("set_from_secret", [])], "render": s.get("render_set", [])}) if (s.get("set_from_secret") or s.get("render_set")) else "-"]
    print("\t".join(f))
PY
}

fail=0
while IFS=$'\t' read -r name kind chart version digest namespace url sha256 file values group repo secretsets; do
  sets=(); if [ "$secretsets" != "-" ]; then
    sec_file="$TMP/secret-vals-${name}.yaml"
    (umask 077; : > "$sec_file")
    if [ "$cmd" = install ]; then
      while IFS=$'\t' read -r path ns sec key; do
        val="$(kubectl get secret "$sec" -n "$ns" -o jsonpath="{.data.$key}" | base64 -d)"
        PATH_KEY="$path" VAL_STR="$val" python3 - "$sec_file" <<'PY'
import json, os, sys
p = sys.argv[1]
data = json.load(open(p)) if os.path.getsize(p) else {}
cur = data
parts = os.environ["PATH_KEY"].split(".")
for k in parts[:-1]:
    cur = cur.setdefault(k, {})
cur[parts[-1]] = os.environ["VAL_STR"]
with open(p, "w", encoding="utf-8") as fh:
    json.dump(data, fh)
PY
      done < <(printf '%s' "$secretsets" | python3 -c 'import json,sys; [print("\t".join([x["path"], x["namespace"], x["secret"], x["key"]])) for x in json.load(sys.stdin)["secrets"]]')
      sets=(-f "$sec_file")
    else
      while IFS= read -r kv; do sets+=(--set-string "$kv"); done < <(printf '%s' "$secretsets" | python3 -c 'import json,sys; [print(x) for x in json.load(sys.stdin)["render"]]')
    fi
  fi
  vals=(); if [ "$values" != "-" ]; then IFS=, read -ra v <<<"$values"; for x in "${v[@]}"; do vals+=(-f "releases/agent-layer/$x"); done; fi
  # Steps in a group other than the core set install only when asked (SPIFFE=1); verify checks them all.
  if [ "$cmd" = install ] && [ "$group" = spiffe ] && [ "${SPIFFE:-0}" != 1 ]; then continue; fi
  case "$kind" in
    repo-chart)
      helm pull "$chart" --repo "$repo" --version "$version" -d "$TMP" >/dev/null
      tgz="$TMP/$chart-$version.tgz"
      got="$(shasum -a 256 "$tgz" | cut -d' ' -f1)"
      if [ "$got" = "$sha256" ]; then echo "ok   pin       $name $version sha256"; else echo "FAIL pin       $name sha256 $got != $sha256"; fail=1; continue; fi
      helm lint "$tgz" ${vals[@]+"${vals[@]}"} >/dev/null && echo "ok   lint      $name" || { echo "FAIL lint      $name"; fail=1; }
      if helm template "$name" "$tgz" -n "$namespace" ${vals[@]+"${vals[@]}"} ${sets[@]+"${sets[@]}"} >"$OUT/$name.yaml" 2>"$TMP/err"; then echo "ok   template  $name"; else echo "FAIL template  $name"; cat "$TMP/err"; fail=1; fi
      [ "$cmd" = install ] && helm upgrade --install "$name" "$tgz" -n "$namespace" --create-namespace ${vals[@]+"${vals[@]}"} --wait --timeout 10m
      rm -f "$tgz"
      ;;
    manifest)
      curl -fsSL "$url" -o "$TMP/$name.yaml"
      got="$(shasum -a 256 "$TMP/$name.yaml" | cut -d' ' -f1)"
      if [ "$got" = "$sha256" ]; then echo "ok   pin       $name sha256"; else echo "FAIL pin       $name sha256 $got != $sha256"; fail=1; continue; fi
      [ "$cmd" = install ] && kubectl apply --server-side -f "$TMP/$name.yaml"
      ;;
    manifest-file)
      echo "ok   file      $name ($file)"
      [ "$cmd" = install ] && kubectl apply -n "$namespace" -f "releases/agent-layer/$file"
      ;;
    local-chart)
      [ "${SKIP_SHARED_POSTGRES:-0}" = 1 ] && continue
      helm dependency build "$chart" >/dev/null
      env_values=(-f "$chart/values-$ENVIRONMENT.yaml")
      helm lint --strict "$chart" "${adapter[@]}" "${env_values[@]}" >/dev/null && echo "ok   lint      $name" || { echo "FAIL lint      $name"; fail=1; continue; }
      helm template "$name" "$chart" -n "$namespace" "${adapter[@]}" "${env_values[@]}" ${vals[@]+"${vals[@]}"} >"$OUT/$name.yaml"
      [ "$cmd" = install ] && helm upgrade --install "$name" "$chart" -n "$namespace" --create-namespace "${adapter[@]}" "${env_values[@]}" ${vals[@]+"${vals[@]}"} --wait --timeout 5m
      ;;
    oci-chart)
      pulled="$(helm pull "$chart" --version "$version" -d "$TMP" 2>&1)"
      got="$(printf '%s\n' "$pulled" | sed -n 's/^Digest: //p')"
      if [ "$got" = "$digest" ]; then echo "ok   pin       $name $version $digest"; else echo "FAIL pin       $name digest $got != $digest"; fail=1; continue; fi
      tgz="$(ls "$TMP"/"$(basename "$chart")"-*.tgz)"
      helm lint "$tgz" ${vals[@]+"${vals[@]}"} >/dev/null && echo "ok   lint      $name" || { echo "FAIL lint      $name"; fail=1; }
      if helm template "$name" "$tgz" -n "$namespace" ${vals[@]+"${vals[@]}"} ${sets[@]+"${sets[@]}"} >"$OUT/$name.yaml" 2>"$TMP/err"; then echo "ok   template  $name"; else echo "FAIL template  $name"; cat "$TMP/err"; fail=1; fi
      [ "$cmd" = install ] && helm upgrade --install "$name" "$tgz" -n "$namespace" --create-namespace ${vals[@]+"${vals[@]}"} ${sets[@]+"${sets[@]}"} --wait --timeout 10m
      rm -f "$tgz"
      ;;
  esac
done < <(steps)
# arm64 gate: every image the rendered charts use must be in the spike's architecture results with arm64=yes.
if [ "$cmd" != install ]; then
  ARCH=spikes/d15-agent-suite/results/arch-results.tsv
  while read -r img; do
    base="${img%@*}"
    if awk -F'\t' -v i="$base" '{ sub(/@.*/, "", $1) } $1 == i && $3 == "arm64=yes" { found = 1 } END { exit !found }' "$ARCH"; then :
    else echo "FAIL arm64     $base is not recorded as arm64=yes in $ARCH"; fail=1; fi
  done < <(grep -h -E '^[[:space:]]+image:' "$OUT"/*.yaml | sed 's/.*image: *//; s/"//g' | grep -v '^$' | sort -u)
  [ "$fail" = 0 ] && echo "ok   arm64     every rendered image has an arm64 build"
fi
echo "agent-layer $cmd: $([ $fail = 0 ] && echo ok || echo FAIL)"
exit $fail

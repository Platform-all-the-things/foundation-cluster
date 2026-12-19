#!/usr/bin/env bash
# Install the cloud-adapter and smoke-check charts on one cluster.
# Usage: scripts/install.sh <local|gke|aks> [environment]   (environment default: local)
# EKS has no install path here (plan: render and lint only) and is refused.
set -euo pipefail
cd "$(dirname "$0")/.."
PROVIDER="${1:?usage: install.sh <local|gke|aks> [environment]}"
ENVIRONMENT="${2:-local}"
NAMESPACE="${NAMESPACE:-foundation-smoke}"

if [ "$PROVIDER" = eks ]; then
  echo "install.sh: eks is render-and-lint only in this showcase (plan D4/D14); not installing." >&2
  exit 1
fi
[ -f "adapters/$PROVIDER/values.yaml" ] || { echo "install.sh: unknown provider '$PROVIDER'" >&2; exit 1; }

kubectl config current-context
echo "install.sh: installing on $(kubectl config current-context), provider=$PROVIDER, environment=$ENVIRONMENT" >&2
read -r -p "Continue? [y/N] " ans; [ "$ans" = y ] || [ "$ans" = Y ] || exit 1

helm upgrade --install cloud-adapter charts/cloud-adapter -n kube-system \
  -f "adapters/$PROVIDER/values.yaml" --wait

kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$NAMESPACE"

helm dependency build charts/smoke-check >/dev/null
helm upgrade --install smoke-check charts/smoke-check -n "$NAMESPACE" \
  -f "adapters/$PROVIDER/values.yaml" -f "charts/smoke-check/values-$ENVIRONMENT.yaml" --wait --timeout 5m

helm test smoke-check -n "$NAMESPACE" --timeout 2m
echo "install.sh: ok"

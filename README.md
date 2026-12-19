# foundation-cluster

Infrastructure that other repositories depend on (plan section 4): a local kind config,
the cloud adapter for GKE, AKS and EKS, and the shared Helm library chart every service
in the organisation builds on. Owned by `platform-foundation` (profile `foundation`).

## Contents

| Path | Purpose |
|---|---|
| `charts/platform-service` | Library chart: Deployment, Service, ServiceAccount, helm-test templates and the OpenTelemetry env block every application chart includes. Validates the org label and digest-pinning contract before rendering anything. |
| `charts/cloud-adapter` | Per-cluster resources that differ by cloud: a StorageClass, the platform namespaces (Pod Security `restricted`) and a cloud-facts ConfigMap. Installed once per cluster with `-f adapters/<provider>/values.yaml`. |
| `charts/smoke-check` | Minimal service (unprivileged nginx) that proves publish-to-GHCR and install work end to end, before the real service repos exist. |
| `adapters/{local,gke,aks,eks}/values.yaml` | The one file per cloud that a chart installs with. `eks` sets `installable: false`: render and lint only, no install target. |
| `kind/kind-config.yaml` | Local install target 1 (plan D14): single-node kind cluster for the arm64/amd64 second machine. |
| `scripts/install.sh` | Installs the cloud adapter and `smoke-check` on one cluster: `scripts/install.sh local`, `scripts/install.sh gke staging`. Refuses `eks`. |
| `scripts/render-matrix.sh` | Local run of what CI runs: `governance-org/tools/helm_render_matrix.sh` (lint, render, schema-validate, policy-check, every chart × every adapter × every environment) plus this repo's guard checks. |
| `scripts/guard-checks.sh` | Negative tests: confirms the library's `fail` guards actually refuse a missing adapter, a `latest` tag, an unpinned digest, a sandbox chart aimed at staging, an open load balancer with no allowlist, and a malformed namespace name. |

## Cloud adapter contract

Every application chart depends on `platform-service` and takes `global.cloud.provider`,
`global.environment` and `global.org.{profile,owner,repo}` from `-f adapters/<provider>/values.yaml`
plus an environment values file. Missing or invalid values fail the render (`helm template`/`helm install`),
not a Kubernetes admission step later. Images must carry `image.digest` (a `sha256:` digest); `image.tag: latest`
is refused.

## Running the checks locally

```bash
# needs helm, kubeconform and a clone of governance-org next to this repo
GOVERNANCE_DIR=../governance-org scripts/render-matrix.sh

# install target 1: local kind cluster
kind create cluster --name platform-all-the-things --config kind/kind-config.yaml
scripts/install.sh local
```

Install targets, in priority order (plan): local kind, then GKE, then AKS. EKS is render
and lint only — `scripts/install.sh eks` exits with an error by design.

## CI

`.github/workflows/ci.yml` calls `governance-org`'s reusable `helm-chart-ci.yml`: it lints,
renders, schema-validates and policy-checks every chart against all four adapters, then
installs the application charts on a kind cluster and runs `helm test`.
`.github/workflows/publish-charts.yml` calls `helm-chart-publish.yml` on a `v<major>.<minor>.<patch>`
tag: every chart is packaged, pushed to `ghcr.io/platform-all-the-things/charts/<name>` as an
OCI artifact, and given a build-provenance attestation.

## Licences

Code: Apache-2.0 (`LICENSE`). The `nginx-unprivileged` image used by `smoke-check` carries
its own licence (BSD-2-Clause / MIT, upstream nginx), unrelated to this repository's code licence.

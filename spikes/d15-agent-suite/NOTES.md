# D15 layer 3 spike: agent suite notes

Date: 2026-12-20. Scope: kagent, agentregistry, Gateway API with agentgateway, SPIFFE/SPIRE, and Agent Substrate (optional).
Method: upstream release APIs, `helm pull` / `helm template` / `helm lint`, and anonymous registry queries (`scripts/verify-arch.sh`, curl and jq only).
Not done: any install. This machine has no docker, kubectl or crane, and nothing was installed. Gate items that need a running cluster are marked **not run**.

## Pinned versions (details in `versions.yaml`)

| Piece | Version | Released | Licence | Chart | Images arm64 + amd64 |
|---|---|---|---|---|---|
| Gateway API CRDs | v1.7.1 (standard channel) | 2026-12-18 | Apache-2.0 | release manifest, sha256 pinned | no images |
| agentgateway | v1.8.1 | 2026-12-01 | Apache-2.0 | OCI `cr.agentgateway.dev/charts/agentgateway{,-crds}` | 2 of 2 yes |
| kagent | 1.1.0 | 2026-12-18 | Apache-2.0 | OCI `ghcr.io/kagent-dev/kagent/helm/kagent{,-crds}` | 6 of 6 yes |
| agentregistry | v0.5.0 | 2026-12-08 | Apache-2.0 | OCI `ghcr.io/agentregistry-dev/agentregistry/charts/agentregistry` | 2 of 2 yes |
| SPIFFE/SPIRE | chart `spire` 0.31.1 (SPIRE 1.16.0), `spire-crds` 0.6.1 | 2026-11 | Apache-2.0 | Helm repo `spiffe.github.io/helm-charts-hardened` | 11 of 11 yes |
| Agent Substrate (optional) | v1.1.0 | 2026-12-15 | Apache-2.0 | none in the stable release (finding F2) | 9 of 9 yes |

30 distinct images checked, 30 have both linux/amd64 and linux/arm64 (`results/arch-results.tsv`, with index digests; registry.k8s.io does not return a digest header to this script, so those two rows show `no-digest`).
The three kagent harness images the chart pins by digest match the 1.1.0 tags. Two SPIRE helper images (`chainguard/bash`, `min-toolkit-debug`) are pinned by digest upstream with a `latest` tag; both are multi-arch.

## Gate results

| # | Gate item | Result | Evidence and caveats |
|---|---|---|---|
| 1 | Install by Helm on kind, render for three adapters | **Partial** | `helm lint` and `helm template` pass for all 7 charts (`results/render-results.txt`). Install on kind **not run** (no docker). Adapter wrapping **not done**: spike values are cloud-neutral. Agent Substrate has no Helm chart in a stable release (F2). |
| 2 | agentgateway enforces a tool grant for a kagent agent, ungranted call denied | **Capability present, not run** | `AgentgatewayPolicy.spec.backend.mcp.authorization` (CEL, action Allow/Require/Deny) is in the 1.8.1 OSS CRDs; list calls are filtered, calls are rejected. CEL exposes `mcp.tool.name`, `jwt.*` and `source.spiffeId`. `examples/mcp-tool-grant.yaml` validates against the CRDs (`results/crd-validation.txt`). The kagent-to-gateway-to-tool path was not exercised. |
| 3 | agentregistry driven from files in a repository | **Pass, with a conflict with D11** | `arctl apply -f` takes YAML (`ar.dev/v1alpha1`: Agent, MCPServer, Skill, Prompt, Model, Deployment; multi-document files, `-n` namespaces). Records are stored in PostgreSQL, so a database service is required; D11 says "no database service". Either revise D11 or run agentregistry as an optional piece fed by a CI `arctl apply` step. No in-cluster reconciler from git was found. |
| 4 | Demo features are in the open-source editions | **Pass on what was checked** | All five repos are Apache-2.0 and their READMEs name no paid tier. MCP authorization, JWT auth, A2A and MCP backends are in the OSS CRDs; kagent SandboxAgent, Harness, WorkerPool and model providers are in the OSS chart; `arctl apply` is in the OSS release. The decision doc does not list the demo features, so this is "present in OSS source", not a comparison against a vendor tier page. |
| 5 | kagent can run agents on Agent Substrate | **Pass at chart and code level, not run** | kagent 1.1.0 ships `substrateWorkerPool`, `harnesses` and a `SandboxAgent` CR; its `go.mod` builds against `go.ate.dev/substrate v1.1.0` (via a `kagent-dev/substrate` fork replace). Runtime not tested. Substrate needs Kubernetes 1.36+ and node kernel 6.7+, so it stays an isolated add-on as D15 allows. |

## Findings

- **F1 Fast-moving.** Every piece cut a release in the last 3 weeks. Pin by digest, bump deliberately.
- **F2 Substrate has no stable Helm chart.** `charts/substrate` (version 0.1.0, "preview, new installs only") exists on main but not at tag v1.1.0, and `oci://ghcr.io/agent-substrate/substrate/charts/substrate` is not pullable. v1.1.0 installs with the `ate-setup` Go tool, which needs docker and ko. Images are published and multi-arch. Gate item 1 fails for Substrate as a Helm install today; it is optional, so the happy path is not blocked.
- **F3 kagent needs an external PostgreSQL.** The 1.1.0 chart has no Postgres of its own: Secrets `kagent-postgres-owner` and `kagent-postgres-readwrite` must exist. A small Postgres (postgres:18 is multi-arch) has to be added to the local profile. pgvector is optional (`config.database.vectorEnabled`).
- **F4 agentregistry bundled Postgres is dev/eval only** (chart says so). Fine for the spike. External Postgres for staging.
- **F5 Substrate prerequisites.** Kubernetes 1.36+ with `PodCertificateRequest` and `ClusterTrustBundle` (beta gates on 1.36), kernel 6.7+ on worker nodes, gVisor or Cloud Hypervisor. kind v0.33.0 is installed here; `kind/kind-config.yaml` pins no node image, so a 1.36+ node image and the feature gates would be needed. Whether the Docker VM kernel on the Apple-silicon machine is 6.7+ is unchecked.
- **F6 SPIRE chart lags the release.** SPIRE 1.16.1 is out (2026-12-14); the hardened chart still ships 1.16.0. Pin the chart, not the app.
- **F7 Gateway API.** agentgateway 1.8.1 builds against v1.7.0; CRDs v1.7.1 (standard) should be compatible. Not run.
- **F8 Identity path to confirm in the run.** The gateway can match the caller's SPIFFE ID (`source.spiffeId`, from the mTLS client certificate). Getting SPIRE-issued SVIDs onto kagent agent pods and into the gateway listener's trust bundle is not shown in any upstream doc found; this is the main open integration risk for D15's identity rule.
- **F9 Footprint unmeasured.** Combined memory and CPU of all pieces on a small node is unknown; measure in the kind run.

## Fallbacks per the gate rule

Nothing failed outright, so no box falls back yet. Boxes at risk: registry (D11 conflict, F3/F4 show how much database is involved) and isolated runtime (F2, F5). Keep our own contracts as the interface.

## Next steps (for the phase 4 run, needs docker)

1. `kind create cluster` with a 1.34+ node, install Gateway API CRDs, agentgateway, SPIRE, kagent (plus a Postgres), agentregistry. Time and size each.
2. Apply `examples/mcp-tool-grant.yaml` with a kagent `RemoteMCPServer` pointed at the gateway; confirm grant allowed, ungranted denied (gate 2).
3. Try SPIRE SVID to gateway match on `source.spiffeId` (F8).
4. Optional: a 1.36+ kind node with the feature gates and `ate-setup`, then kagent `substrateWorkerPool.create=true`.

## Files

`versions.yaml` pins. `values/` per-piece values. `examples/mcp-tool-grant.yaml` gate 2 example. `scripts/render.sh` re-renders every chart. `scripts/verify-arch.sh` and `scripts/images.txt` re-check image architectures. `scripts/validate-crd.py` offline CRD validation. `results/` outputs of the above.

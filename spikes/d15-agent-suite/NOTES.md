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
- **F8 Identity path to confirm in the run.** The gateway can match the caller's SPIFFE ID (`source.spiffeId`, from the mTLS client certificate). Getting SPIRE-issued SVIDs onto kagent agent pods and into the gateway listener's trust bundle is not shown in any upstream doc found; this is the main open integration risk for D15's identity rule. Researched in the section "SPIFFE identity path" below.
- **F9 Footprint unmeasured.** Combined memory and CPU of all pieces on a small node is unknown; measure in the kind run.

## SPIFFE identity path (follow-up research, upstream docs and source only)

Sources: agentgateway v1.8.1 (`examples/traffic-spiffe`, `crates/.../control/spiffe.rs`, `schema/cel.md`, controller types and CRDs), kagent 1.1.0 CRDs, Agent Substrate v1.1.0 docs, spiffe-csi v0.4.0 and spiffe-helper v0.12.4 READMEs. Nothing was run.

### What is confirmed

- **Gateway side is native.** agentgateway reads its own X.509-SVID and trust bundle from the SPIFFE Workload API and rotates them. In Kubernetes: `AgentgatewayParameters.spec.spiffe` (empty `{}` means the socket comes from the SPIFFE CSI driver; `csi` or `hostPath` sources are also possible) and the Gateway listener option `agentgateway.dev/tls-certificate-source: SPIFFE`. The controller mounts the socket into the proxy pod. `examples/gateway-spiffe.yaml` validates against the Gateway API and agentgateway CRDs.
- **How `source.spiffeId` is populated.** It is the first `spiffe://` URI SAN of the downstream client certificate, taken after the TLS handshake in which the gateway verifies the chain against the SPIFFE trust bundle (its own trust domain only; federation is not supported). It works for any SPIFFE ID, unlike `source.identity`, which only parses the Istio form `spiffe://td/ns/<ns>/sa/<sa>`. So the CEL grant in `examples/mcp-tool-grant.yaml` is only as good as the caller presenting an SVID.
- **Upstream mTLS to tools is also native**: `AgentgatewayPolicy.backend.tls.certificateSource: SPIFFE`, with `verifySubjectAltNames` to pin the tool server's SPIFFE ID.
- **SPIRE chart already ships the parts for registration**: spire-server, spire-agent, spiffe-csi-driver, spire-controller-manager (`ClusterSPIFFEID` resources) and the OIDC discovery provider (JWKS for JWT-SVIDs).

### The caller side is the gap

kagent 1.1.0 cannot present an SVID on its own, going by the CRDs:
- `RemoteMCPServer.spec.tls` has only `disableVerify`: no client certificate, no CA, no Workload API.
- `Agent` (v1alpha3) has `template`, `harnessRef`, `egressPolicyRefs`, `workspace`: no volumes, volume mounts, pod template or ServiceAccount field. The SPIFFE CSI volume cannot be added to agent pods through the CRD.
- Available per-call credentials: `headersFrom` (static header from a Secret), `tokenPassthrough`, and `actorJwt` (Substrate only).

### Options

| # | Option | Identity the gateway sees | Changes needed | Verdict |
|---|---|---|---|---|
| A | Gateway SPIFFE-native, caller identity from the **Substrate actor JWT** (Substrate mints it and its egress gateway injects it; verified by the issuer's OIDC discovery document; `sub` starts `actor/`) | `jwt.sub`, not a SPIFFE ID | `AgentgatewayPolicy` `jwtAuthentication` pointing at the Substrate IdP; grants written on `jwt.sub` | Works with no pod changes, but needs Substrate (optional in D15), so it cannot be the happy path |
| B | Sidecar or node mesh that gives every pod an SVID and does mTLS for it (for example Istio ambient; agentgateway can speak HBONE and parses `source.identity`) | `source.identity` (Istio form) | Add a mesh; it brings its own CA unless wired to SPIRE | Meets "each agent gets a SPIFFE identity" with no kagent change, at the cost of a large extra component on small nodes |
| C | SPIRE JWT-SVID fetched by `spiffe-helper` into a Secret, referenced from `RemoteMCPServer.headersFrom`; gateway validates with `jwtAuthentication` against the SPIRE OIDC provider JWKS | `jwt.sub` equals the SPIFFE ID | A per-agent spiffe-helper job and Secret refresh (JWT-SVIDs are short-lived and `headersFrom` is static) | Fragile: rotation is not handled by kagent |
| D | Ask kagent upstream to add volumes or a pod template to Agent, and client-cert or Workload API support to `RemoteMCPServer.tls` | `source.spiffeId` | Upstream change | Cleanest end state, not available today |
| E | Envoy SDS or spiffe-helper **inside agentgateway** | n/a | none | Not needed: agentgateway talks to the Workload API directly; SDS is for Envoy. spiffe-helper is for apps that cannot use the Workload API |

### Recommended path

1. **Now (phase 4 spike run):** build the gateway half exactly as upstream shows (SPIRE plus CSI driver, `ClusterSPIFFEID` for the gateway, `AgentgatewayParameters.spiffe`, SPIFFE listener, SPIFFE backend TLS to tools). Test the tool-grant denial with a plain SPIFFE client such as a test pod that has a CSI volume and calls the gateway, to prove `source.spiffeId` matching without kagent in the loop.
2. **For the agent-to-gateway hop, take option A where Substrate runs and option B where it does not**, and keep the grant in the `ToolGrant` contract as an identity string so the gateway policy is generated from it whichever credential carries it. Raise option D upstream.
3. Treat the D15 rule "each agent gets a SPIFFE identity" as **not yet satisfiable end to end with kagent alone**; say so in the plan.

### Gaps and unknowns

- No upstream doc shows kagent agents using SPIRE; nothing here was tested.
- A Gateway API listener that requires a client certificate: the CRD fields shown only set the server certificate source. The standalone example says the listener accepts clients that present a valid certificate, but whether the Kubernetes listener makes client certificates mandatory, or merely optional (so unauthenticated callers still reach CEL with an empty `source.spiffeId`), is not confirmed. Write grants as allow-lists so an empty ID is denied.
- spiffe-csi is marked "pre-production" in its README. spiffe-helper v0.12.4 and spiffe-csi v0.4.0 are the latest releases.
- The SPIRE hardened chart bundles the CSI driver and controller manager, so no extra install, but `ClusterSPIFFEID` objects for gateway and test pods are ours to write.

## Phase 4 build findings (2026-12-20)

- **F10 kagent 1.x cannot run an Agent without Substrate.** `Agent` (v1alpha3) requires `harnessRef`, `Harness.spec.substrate` is required, and the chart's default Harnesses point at a Substrate WorkerPool. Same in 1.0.2. kagent 0.10.7 (`kagent.dev/v1alpha2`, declarative Agent as a Deployment) is the last line that runs an agent without Substrate. This narrows gate item 5: Substrate is not optional for agents on kagent 1.x. The release set pins 1.1.0 and marks the running agent blocked on Substrate; 0.10.7 is the fallback.
- **F11 agentregistry and kagent 1.1.0 use the shared PostgreSQL through Secrets** (`charts/shared-postgres` in foundation-cluster); the agentregistry bundled Postgres is off.

## Fallbacks per the gate rule

Nothing failed outright, so no box falls back yet. Boxes at risk: registry (D11 conflict, F3/F4 show how much database is involved) and isolated runtime (F2, F5). Keep our own contracts as the interface.

## Next steps (for the phase 4 run, needs docker)

1. `kind create cluster` with a 1.34+ node, install Gateway API CRDs, agentgateway, SPIRE, kagent (plus a Postgres), agentregistry. Time and size each.
2. Apply `examples/mcp-tool-grant.yaml` with a kagent `RemoteMCPServer` pointed at the gateway; confirm grant allowed, ungranted denied (gate 2).
3. Try SPIRE SVID to gateway match on `source.spiffeId` (F8).
4. Optional: a 1.36+ kind node with the feature gates and `ate-setup`, then kagent `substrateWorkerPool.create=true`.

## Files

`versions.yaml` pins. `values/` per-piece values. `examples/mcp-tool-grant.yaml` gate 2 example. `examples/gateway-spiffe.yaml` SPIFFE gateway example. `scripts/render.sh` re-renders every chart. `scripts/verify-arch.sh` and `scripts/images.txt` re-check image architectures. `scripts/validate-crd.py` offline CRD validation. `results/` outputs of the above.

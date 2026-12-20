# Agent layer release set

Phase 4 of the showcase: kagent (runs agents), agentregistry (catalog of agents and tools) and agentgateway (Gateway API data plane, tool grants), all on the shared PostgreSQL from `charts/shared-postgres`. Decision D11 was amended to allow that one database.

| Step | What | Pin |
|---|---|---|
| 1 | Gateway API CRDs (standard channel) | v1.7.1, sha256 of the release manifest |
| 2 | `charts/shared-postgres` | local chart, Postgres 18 image by digest |
| 3 | agentgateway CRDs and controller | v1.8.1, chart digests |
| 4 | kagent CRDs and kagent | 1.1.0, chart digests |
| 5 | agentregistry | v0.5.0 (external Postgres, bundled one off) |
| 6 | `manifests/gateway.yaml` | agentgateway Gateway, ClusterIP only |

Everything is multi-arch; `scripts/agent-layer.sh verify` fails if a rendered image has no arm64 build in the spike's results, if a chart digest moved, or if a chart stops linting or rendering. CI runs it on every PR.

```bash
scripts/agent-layer.sh verify     # network only, no cluster
scripts/agent-layer.sh install    # current kube context; needs kubectl, a kind cluster to start with
```

Namespaces: `tooling-agents` (Postgres, kagent, agentregistry, the Gateway; they share it because the connection-string Secrets do not cross namespaces) and `foundation-agentgateway` (the controller). Both are created by `charts/cloud-adapter` with Pod Security `restricted`.

Out of band, never in git: Secret `kagent-openai` (key `OPENAI_API_KEY`) in `tooling-agents` for the model provider.

Status: pins, lint, render and arm64 coverage are verified in CI. Nothing here has been installed on a cluster yet (no container runtime on the build machine); the first install on kind is the next verification step. SPIFFE identity is a separate step, see `spikes/d15-agent-suite/NOTES.md`.

## SPIFFE tool-grant test (plain test pods)

`SPIFFE=1 scripts/agent-layer.sh install` adds SPIRE (pinned, see `release-set.yaml`), then `scripts/spiffe-grant-test.sh` applies `tests/spiffe-grant/` and checks, with two plain pods and no kagent: the granted caller lists and calls `fetch`, the same caller is denied `delete`, a caller with another SPIFFE ID is denied, and a caller with no SVID is denied. The grant is the allow-list in `tests/spiffe-grant/gateway.yaml`, written from a `ToolGrant` identity string (`<caller SPIFFE ID> may call <tool>`). Manifests validate offline against the pinned CRDs. **Not run on a cluster yet.**

## Findings from building this

- **kagent 1.0 and later cannot run an Agent without Agent Substrate.** In the 1.1.0 and 1.0.2 CRDs `Agent` needs a `Harness` and `Harness.spec.substrate` is required, so installing kagent gives a control plane, UI and model/tool objects but no runnable agent until a Substrate WorkerPool exists (Kubernetes 1.36+, node kernel 6.7+, no stable Helm chart). kagent 0.10.7 (2026-11-23) still ran declarative agents as plain Deployments; moving the pin there is the way to run an agent on today's kind, at the cost of an older API (`kagent.dev/v1alpha2`) and a different database setting (`database.postgres.url`). This set keeps 1.1.0 and treats the running agent as blocked on Substrate.
- Both kagent and agentregistry take their connection string from a Secret the shared Postgres chart writes, so no password is in git; kagent 0.10.7 would need the URL passed inline or as a file instead.

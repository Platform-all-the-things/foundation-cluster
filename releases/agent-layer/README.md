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

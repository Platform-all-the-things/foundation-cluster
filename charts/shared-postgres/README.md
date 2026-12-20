# shared-postgres

One small PostgreSQL 18 for in-cluster platform services, added by decision D11 (amended) for the agent layer (kagent and agentregistry both store state in PostgreSQL).

- Single instance StatefulSet, official multi-arch image pinned by digest, restricted security context, ClusterIP only, NetworkPolicy limited to the release namespace plus `networkPolicy.allowedNamespaces`.
- `databases[]` lists one database per service. Each gets an owner login and an optional read/write login. A post-install/upgrade Job creates what is missing and resets passwords to the generated ones; it is safe to re-run.
- Passwords are generated on first install (`randAlphaNum`, kept across upgrades with `lookup`). Nothing secret is in git. The chart writes the connection-string Secret each service expects, in its own namespace; consumers must run in that namespace.
- `helm test` logs in with every connection string and checks it lands in the right database.

Not provided in `in-cluster` mode: backups, replication, TLS (connections use `sslmode=disable` inside the cluster), pgvector. That mode is for local and test tiers only; a production render refuses it.

## External mode (staging and production)

`mode: external` skips the StatefulSet and writes the same Secret names pointing at a managed database (Cloud SQL, Azure Database for PostgreSQL, RDS) with `sslmode=require`. The endpoint comes from `global.cloud.database` in the cloud adapter (placeholder `.invalid` hosts: set the real one at install time). A bootstrap Job creates each service database and logins using an admin password from `external.adminSecret` (an existing Secret, never in git), or set `external.credentialsSecret` when IaC already created them. Nothing is provisioned in the cloud by this chart.

After `helm uninstall`, the data volume and the `<release>-credentials` Secret remain so a reinstall still matches. Delete both for a clean start.

```bash
helm install shared-postgres charts/shared-postgres -n tooling-agents \
  -f adapters/local/values.yaml -f charts/shared-postgres/values-local.yaml
```

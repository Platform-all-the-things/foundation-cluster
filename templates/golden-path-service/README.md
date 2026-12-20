# Golden-Path Service Chart Template (Unvendored `platform-service`)

This template scaffolds a new Platform-all-the-things service chart that consumes the `platform-service` library chart as an OCI Helm dependency instead of copying a vendored `charts/platform-service` directory into each service repository.

## Usage

```bash
scripts/scaffold-service.sh \
  --name demo-golden-svc \
  --repo release-app-demo-golden \
  --out /tmp/demo-golden-svc \
  --chart-repo oci://ghcr.io/platform-all-the-things/charts
```

For local CI without GHCR publishing, point `--chart-repo` at a local `registry:2` OCI registry (`oci://127.0.0.1:5000/charts`) and run `helm dependency update --plain-http`.

## Drift Verification

Use `scripts/check-platform-service-drift.sh` to verify either:
- `--oci <chart-dir>`: confirms `Chart.yaml` consumes `platform-service` from an `oci://` repository, no vendored sibling copy exists, and the downloaded `charts/platform-service-*.tgz` matches canonical `charts/platform-service`.
- `--vendored <vendored-dir>`: confirms a legacy vendored copy has zero drift from canonical `charts/platform-service` (ignoring `VENDORED.md`).

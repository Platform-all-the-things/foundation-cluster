# Sample client config

A fictional client ("acme") used by CI to prove the core is reusable: the same charts render for another
owning team and another namespace list. A real client keeps this directory in its own `client-<name>-config`
repo, pinned to a released core version. What a client supplies:

- `adapters/<provider>/values.yaml`: `global.org.owner` (owning team), `namespaces` (platform namespaces),
  region, database host and storage class for that cloud.
- Later phases add `compliance-profile.yaml`, `policy/allowed-registries.json` and the platform BOM.

The core refuses to render when the owner or the namespace list is missing.

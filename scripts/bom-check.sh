#!/usr/bin/env bash
# Capability A1 verification: verify platform-bom.yaml has zero skew against charts,
# agent-layer release-set.yaml, and CI tooling pins, and run negative skew tests.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 scripts/bom_skew_check.py --root .
python3 -m unittest discover -s tests/bom -v
echo "bom-check: ok"

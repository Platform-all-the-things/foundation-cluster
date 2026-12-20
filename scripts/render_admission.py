#!/usr/bin/env python3
"""Render admission policies from client data, so no registry or signing identity lives in a template.

  render_admission.py gatekeeper [--registries policy/allowed-registries.json]
  render_admission.py kyverno    [--signing policy/signing.json] [--registries ...]
                                 [--mode key --pubkey-file F --governed-registry HOST/PATH]   (test override)

Inputs (client config):
  policy/allowed-registries.json   {"allowed_registries": ["ghcr.io", ...]}
  policy/signing.json              {"mode": "keyless"|"key", "keyless": {"issuer", "subject_regexp"},
                                    "governed_registry", "attestation_types": [...]}
Refuses (exit 2, message on stderr) rather than rendering a policy that would allow too much.
"""
import argparse, json, re, sys

HERE_TPL = "admission"
KEYLESS_ISSUER = re.compile(r"^https://[A-Za-z0-9._/-]+$")


def die(msg):
    print(f"render_admission: {msg}", file=sys.stderr)
    sys.exit(2)


def load(path, what):
    try:
        return json.load(open(path))
    except FileNotFoundError:
        die(f"{what} not found: {path} (supplied by the client config)")
    except json.JSONDecodeError as e:
        die(f"{what} is not valid JSON: {e}")


def registries(path):
    regs = load(path, "allowed registries").get("allowed_registries")
    if not isinstance(regs, list) or not regs:
        die("allowed_registries must be a non-empty list: an empty allowlist would refuse everything or be mistaken for open")
    for r in regs:
        if not isinstance(r, str) or not re.fullmatch(r"[a-z0-9.-]+(:[0-9]+)?", r) or r in ("*", ""):
            die(f"allowed registry {r!r} is not a plain host name")
    return regs


def gatekeeper(args):
    regs = registries(args.registries)
    tpl = open(f"{HERE_TPL}/gatekeeper/constraint.yaml.tpl").read()
    print(tpl.replace("@REGISTRIES@", json.dumps(regs)))


def attestor(mode, signing, pubkey_file):
    if mode == "key":
        if not pubkey_file:
            die("signing mode key needs a public key")
        pub = open(pubkey_file).read().strip().splitlines()
        return ["- keys:", "    publicKeys: |-"] + ["      " + l for l in pub] + ["    rekor:", "      ignoreTlog: true", "    ctlog:", "      ignoreSCT: true"]
    if mode == "keyless":
        k = signing.get("keyless") or {}
        issuer, subject = k.get("issuer"), k.get("subject_regexp")
        if not issuer or not KEYLESS_ISSUER.match(issuer):
            die("keyless signing needs an https issuer")
        if not subject:
            die("keyless signing needs subject_regexp: without an identity any signer would be accepted")
        if subject in (".*", ".+", "^.*$", "^.+$") or not subject.startswith("^") or not subject.endswith("$"):
            die("subject_regexp must be anchored (^...$) and name a workflow identity, not match any signer")
        try:
            re.compile(subject)
        except re.error as e:
            die(f"subject_regexp is not a valid expression: {e}")
        return ["- keyless:", f"    issuer: {json.dumps(issuer)}", f"    subjectRegExp: {json.dumps(subject)}",
                "    rekor:", "      url: https://rekor.sigstore.dev"]
    die(f"signing mode {mode!r} is not key or keyless")


def kyverno(args):
    signing = load(args.signing, "signing identity")
    mode = args.mode or signing.get("mode")
    governed = args.governed_registry or signing.get("governed_registry")
    types = signing.get("attestation_types") or []
    if not governed or "*" in governed.split("/")[0]:
        die("governed_registry must name a registry (host or host/path)")
    regs = registries(args.registries)
    if governed.split("/")[0] not in regs:
        die(f"governed_registry {governed!r} is not in the allowed registries")
    for t in types:
        if not isinstance(t, str) or not t.startswith("http"):
            die(f"attestation type {t!r} is not a predicate type URI")
    ents = attestor(mode, signing, args.pubkey_file)
    ind = lambda n: "\n".join(" " * n + l for l in ents)
    out = [
        "apiVersion: kyverno.io/v1", "kind: ClusterPolicy", "metadata:", "  name: verify-release-images", "spec:",
        "  validationFailureAction: Enforce", "  webhookTimeoutSeconds: 30", "  failurePolicy: Fail", "  rules:",
        "    - name: signed-and-attested", "      match:", "        any:", "          - resources:", "              kinds: [Pod]",
        "              namespaceSelector:", "                matchLabels:", "                  image-signature: enforce",
        "      verifyImages:",
        f"        - imageReferences: [\"{governed}/*\"]", "          mutateDigest: false", "          verifyDigest: false", "          required: true",
        "          attestors:", "            - entries:", ind(16),
    ]
    if types:
        out += [f"        - imageReferences: [\"{governed}/*\"]", "          mutateDigest: false", "          verifyDigest: false", "          required: true", "          attestations:"]
        for t in types:
            out += [f"            - type: {t}", "              attestors:", "                - entries:", ind(20)]
    print("\n".join(out))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("kind", choices=["gatekeeper", "kyverno"])
    ap.add_argument("--registries", default="policy/allowed-registries.json")
    ap.add_argument("--signing", default="policy/signing.json")
    ap.add_argument("--mode")
    ap.add_argument("--pubkey-file")
    ap.add_argument("--governed-registry")
    a = ap.parse_args()
    {"gatekeeper": gatekeeper, "kyverno": kyverno}[a.kind](a)


if __name__ == "__main__":
    main()

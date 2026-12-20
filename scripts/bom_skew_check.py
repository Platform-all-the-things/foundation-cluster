#!/usr/bin/env python3
"""Verify platform-bom.yaml against local charts, agent-layer release-set.yaml, and CI tooling pins.

Fails on any version, digest, CRD-to-controller, or Kubernetes tier minor skew.
"""
import argparse
import os
import re
import sys

import yaml

DIGEST_RE = re.compile(r"^sha256:[a-f0-9]{64}$")
SHA256_RE = re.compile(r"^[a-f0-9]{64}$")
MINOR_RE = re.compile(r"^(\d+)\.(\d+)$")
GATEWAY_API_VER_RE = re.compile(r"/releases/download/(v[0-9]+\.[0-9]+\.[0-9]+)/")


def _parse_minor(ver):
    m = MINOR_RE.match(str(ver or "").strip())
    if not m:
        return None
    return int(m.group(1)), int(m.group(2))


def check_kubernetes_skew(bom):
    problems = []
    k8s = bom.get("kubernetes") or {}
    rng = k8s.get("supportedMinorRange") or {}
    min_v = _parse_minor(rng.get("min"))
    max_v = _parse_minor(rng.get("max"))
    if not min_v or not max_v or min_v > max_v:
        return ["kubernetes.supportedMinorRange must define valid min <= max minor versions"]

    tiers = k8s.get("tiers") or {}
    parsed_tiers = {}
    for tier, cfg in tiers.items():
        v = _parse_minor((cfg or {}).get("k8s"))
        if not v:
            problems.append(f"kubernetes.tiers.{tier}.k8s is invalid: {cfg!r}")
            continue
        parsed_tiers[tier] = v
        if v < min_v or v > max_v:
            problems.append(
                f"kubernetes tier {tier} version {v[0]}.{v[1]} is outside supported range {rng['min']}..{rng['max']}"
            )

    max_skew = int(k8s.get("maxTierMinorSkew", 1))
    if "staging" in parsed_tiers and "production" in parsed_tiers:
        s_maj, s_min = parsed_tiers["staging"]
        p_maj, p_min = parsed_tiers["production"]
        if s_maj != p_maj or abs(s_min - p_min) > max_skew:
            problems.append(
                f"kubernetes version skew between staging ({s_maj}.{s_min}) and production ({p_maj}.{p_min}) exceeds maxTierMinorSkew={max_skew}"
            )
    return problems


def check_paired_components(bom):
    problems = []
    agent_layer = bom.get("agentLayer") or {}
    for pair in bom.get("pairedComponents") or []:
        if not isinstance(pair, list) or len(pair) != 2:
            problems.append(f"pairedComponents entry must have 2 names: {pair!r}")
            continue
        left_name, right_name = pair
        left = agent_layer.get(left_name)
        right = agent_layer.get(right_name)
        if not left or not right:
            problems.append(f"pairedComponents references missing BOM component: {pair}")
            continue
        if str(left.get("version")) != str(right.get("version")):
            problems.append(
                f"paired component version skew: {left_name}={left.get('version')} != {right_name}={right.get('version')}"
            )
        left_ov = left.get("overrides") or {}
        right_ov = right.get("overrides") or {}
        for tier in sorted(set(left_ov.keys()) | set(right_ov.keys())):
            lv = (left_ov.get(tier) or {}).get("version")
            rv = (right_ov.get(tier) or {}).get("version")
            if str(lv) != str(rv):
                problems.append(
                    f"paired component {tier} override skew: {left_name}={lv} != {right_name}={rv}"
                )
    return problems


def check_agent_layer_release_set(bom, release_set_path):
    problems = []
    try:
        with open(release_set_path, encoding="utf-8") as fh:
            rset = yaml.safe_load(fh) or {}
    except (OSError, yaml.YAMLError) as exc:
        return [f"cannot read release-set {release_set_path}: {exc}"]

    bom_components = bom.get("agentLayer") or {}
    steps = {
        s["name"]: s
        for s in (rset.get("steps") or [])
        if isinstance(s, dict) and s.get("kind") in ("manifest", "oci-chart", "repo-chart")
    }

    for name in sorted(set(bom_components.keys()) - set(steps.keys())):
        problems.append(f"BOM component {name!r} is missing from release-set.yaml")
    for name in sorted(set(steps.keys()) - set(bom_components.keys())):
        problems.append(f"release-set.yaml step {name!r} is not pinned in platform-bom.yaml")

    for name, expected in bom_components.items():
        actual = steps.get(name)
        if not actual:
            continue
        kind = actual.get("kind")
        if kind == "manifest":
            m = GATEWAY_API_VER_RE.search(str(actual.get("url", "")))
            actual_ver = m.group(1) if m else ""
            if actual_ver != str(expected.get("version")):
                problems.append(
                    f"agentLayer.{name} version skew: BOM={expected.get('version')} vs release-set={actual_ver}"
                )
            if str(actual.get("sha256", "")) != str(expected.get("sha256", "")):
                problems.append(
                    f"agentLayer.{name} sha256 skew: BOM={expected.get('sha256')} vs release-set={actual.get('sha256')}"
                )
            if not SHA256_RE.match(str(expected.get("sha256", ""))):
                problems.append(f"agentLayer.{name} sha256 is not a valid 64-hex digest")
        else:
            if str(actual.get("version", "")) != str(expected.get("version", "")):
                problems.append(
                    f"agentLayer.{name} version skew: BOM={expected.get('version')} vs release-set={actual.get('version')}"
                )
            pin_key = "digest" if kind == "oci-chart" else "sha256"
            if str(actual.get(pin_key, "")) != str(expected.get(pin_key, "")):
                problems.append(
                    f"agentLayer.{name} {pin_key} skew: BOM={expected.get(pin_key)} vs release-set={actual.get(pin_key)}"
                )
            pin_val = str(expected.get(pin_key, ""))
            if pin_key == "digest" and not DIGEST_RE.match(pin_val):
                problems.append(f"agentLayer.{name} digest is invalid: {pin_val!r}")
            if pin_key == "sha256" and not SHA256_RE.match(pin_val):
                problems.append(f"agentLayer.{name} sha256 is invalid: {pin_val!r}")

            exp_ov = expected.get("overrides") or {}
            act_ov = actual.get("overrides") or {}
            for tier in sorted(set(exp_ov.keys()) | set(act_ov.keys())):
                if tier not in act_ov:
                    problems.append(f"agentLayer.{name}.overrides.{tier} missing from release-set.yaml")
                    continue
                if tier not in exp_ov:
                    problems.append(f"agentLayer.{name}.overrides.{tier} unpinned in platform-bom.yaml")
                    continue
                if str(act_ov[tier].get("version", "")) != str(exp_ov[tier].get("version", "")):
                    problems.append(
                        f"agentLayer.{name}.overrides.{tier} version skew: BOM={exp_ov[tier].get('version')} vs release-set={act_ov[tier].get('version')}"
                    )
                if str(act_ov[tier].get(pin_key, "")) != str(exp_ov[tier].get(pin_key, "")):
                    problems.append(
                        f"agentLayer.{name}.overrides.{tier} {pin_key} skew: BOM={exp_ov[tier].get(pin_key)} vs release-set={act_ov[tier].get(pin_key)}"
                    )
    return problems


def check_local_charts(bom, charts_dir):
    problems = []
    bom_charts = bom.get("charts") or {}
    if not os.path.isdir(charts_dir):
        return [f"charts directory not found: {charts_dir}"]

    disk_charts = {
        d
        for d in os.listdir(charts_dir)
        if os.path.isfile(os.path.join(charts_dir, d, "Chart.yaml"))
    }
    for name in sorted(set(bom_charts.keys()) - disk_charts):
        problems.append(f"BOM chart {name!r} does not exist in {charts_dir}")
    for name in sorted(disk_charts - set(bom_charts.keys())):
        problems.append(f"chart {name!r} in {charts_dir} is not pinned in platform-bom.yaml")

    for name, expected in bom_charts.items():
        cdir = os.path.join(charts_dir, name)
        if not os.path.isdir(cdir):
            continue
        with open(os.path.join(cdir, "Chart.yaml"), encoding="utf-8") as fh:
            meta = yaml.safe_load(fh) or {}
        if str(meta.get("version", "")) != str(expected.get("version", "")):
            problems.append(
                f"charts.{name} version skew: BOM={expected.get('version')} vs Chart.yaml={meta.get('version')}"
            )
        if "appVersion" in expected and str(meta.get("appVersion", "")) != str(expected.get("appVersion", "")):
            problems.append(
                f"charts.{name} appVersion skew: BOM={expected.get('appVersion')} vs Chart.yaml={meta.get('appVersion')}"
            )
        if "image" in expected:
            with open(os.path.join(cdir, "values.yaml"), encoding="utf-8") as fh:
                vals = yaml.safe_load(fh) or {}
            actual_img = vals.get("image") or {}
            exp_img = expected["image"]
            for field in ("repository", "tag", "digest"):
                if str(actual_img.get(field, "")) != str(exp_img.get(field, "")):
                    problems.append(
                        f"charts.{name}.image.{field} skew: BOM={exp_img.get(field)} vs values.yaml={actual_img.get(field)}"
                    )
            if not DIGEST_RE.match(str(actual_img.get("digest", ""))):
                problems.append(f"charts.{name}.image.digest is not a valid sha256 digest")
    return problems


def check_ci_tooling(bom, ci_workflow_path):
    problems = []
    tooling = bom.get("tooling") or {}
    try:
        with open(ci_workflow_path, encoding="utf-8") as fh:
            text = fh.read()
    except OSError as exc:
        return [f"cannot read CI workflow {ci_workflow_path}: {exc}"]

    exp_helm = str(tooling.get("helm", ""))
    helm_versions = set(re.findall(r"version:\s*(v[0-9]+\.[0-9]+\.[0-9]+)", text))
    if not helm_versions:
        problems.append("no helm version pin found in CI workflow")
    elif helm_versions != {exp_helm}:
        problems.append(f"CI helm version skew: BOM={exp_helm} vs ci.yml={sorted(helm_versions)}")

    exp_kind = str(tooling.get("kind", ""))
    kind_versions = set(re.findall(r"kind\.sigs\.k8s\.io/dl/(v[0-9]+\.[0-9]+\.[0-9]+)/", text))
    if not kind_versions:
        problems.append("no kind version pin found in CI workflow")
    elif kind_versions != {exp_kind}:
        problems.append(f"CI kind version skew: BOM={exp_kind} vs ci.yml={sorted(kind_versions)}")

    return problems


def validate_repo(root, bom_path=None):
    bom_file = bom_path or os.path.join(root, "platform-bom.yaml")
    try:
        with open(bom_file, encoding="utf-8") as fh:
            bom = yaml.safe_load(fh) or {}
    except (OSError, yaml.YAMLError) as exc:
        return [f"cannot read BOM {bom_file}: {exc}"]

    problems = []
    problems.extend(check_kubernetes_skew(bom))
    problems.extend(check_paired_components(bom))
    problems.extend(
        check_agent_layer_release_set(
            bom, os.path.join(root, "releases", "agent-layer", "release-set.yaml")
        )
    )
    problems.extend(check_local_charts(bom, os.path.join(root, "charts")))
    problems.extend(
        check_ci_tooling(bom, os.path.join(root, ".github", "workflows", "ci.yml"))
    )
    return problems


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=".")
    parser.add_argument("--bom", default=None)
    args = parser.parse_args(argv)

    problems = validate_repo(os.path.abspath(args.root), args.bom)
    for p in problems:
        print(f"FAIL {p}")
    if problems:
        print(f"bom-skew-check: FAIL ({len(problems)} skew issue(s))")
        return 1
    print("bom-skew-check: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())

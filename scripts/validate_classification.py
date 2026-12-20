#!/usr/bin/env python3
"""Validate a client's data-classification policy (the contract tool servers enforce).

  validate_classification.py POLICY.json [--require-resource NAME ...]

A policy is client data, not core code: ordered levels, the clearance of each role and each agent, and a label for every
field of every resource (a label is a level, or [resource] for a nested resource). The tool server fails closed on anything
unknown, so this check refuses a policy that would silently hide data or leave it unlabelled. Exit 0 ok, 1 problems.
"""
import argparse, json, sys


def check(p, required=()):
    errs = []
    if not isinstance(p, dict) or p.get("schema_version") != 1:
        return ["schema_version must be 1"]
    levels = p.get("levels")
    if not isinstance(levels, list) or len(levels) < 2 or not all(isinstance(l, str) and l for l in levels):
        errs.append("levels must be a list of at least two non-empty names, lowest first")
        levels = []
    elif len(set(levels)) != len(levels):
        errs.append("levels must be unique")
    for kind in ("roles", "agents"):
        m = p.get(kind)
        if not isinstance(m, dict) or not m:
            errs.append(f"{kind} must be a non-empty map to a level")
            continue
        for name, lvl in m.items():
            if lvl not in levels:
                errs.append(f"{kind}.{name}: level {lvl!r} is not one of {levels}")
            if kind == "roles" and name != name.lower():
                errs.append(f"roles.{name}: role names are matched in lower case")
    res = p.get("resources")
    if not isinstance(res, dict) or not res:
        return errs + ["resources must be a non-empty map"]
    for r in required:
        if r not in res:
            errs.append(f"required resource {r!r} is missing")
    for rname, fields in res.items():
        if not isinstance(fields, dict) or not fields:
            errs.append(f"resources.{rname}: needs at least one labelled field")
            continue
        for f, label in fields.items():
            if isinstance(label, list):
                if len(label) != 1 or label[0] not in res:
                    errs.append(f"resources.{rname}.{f}: nested label must be [existing resource], got {label!r}")
            elif label not in levels:
                errs.append(f"resources.{rname}.{f}: label {label!r} is not one of {levels}")
    # nested references must not loop (a loop would never finish filtering)
    def loops(start):
        seen, stack = set(), [start]
        while stack:
            cur = stack.pop()
            for label in res.get(cur, {}).values():
                if isinstance(label, list) and label and label[0] in res:
                    if label[0] == start:
                        return True
                    if label[0] not in seen:
                        seen.add(label[0]); stack.append(label[0])
        return False
    for r in res:
        if isinstance(res[r], dict) and loops(r):
            errs.append(f"resources.{r}: nested references loop back to itself")
    # every level a role or agent can hold must exist, and the top level must be reachable by some role
    if levels and isinstance(p.get("roles"), dict) and p["roles"] and levels[-1] not in p["roles"].values():
        errs.append(f"no role reaches the top level {levels[-1]!r}: its fields could never be read")
    return errs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("policy")
    ap.add_argument("--require-resource", action="append", default=[])
    a = ap.parse_args()
    try:
        p = json.load(open(a.policy))
    except (OSError, json.JSONDecodeError) as e:
        print(f"classification policy unreadable: {e}")
        sys.exit(1)
    errs = check(p, a.require_resource)
    for e in errs:
        print(f"PROBLEM {e}")
    print(f"classification {a.policy}: {'FAIL' if errs else 'ok'}")
    sys.exit(1 if errs else 0)


if __name__ == "__main__":
    main()

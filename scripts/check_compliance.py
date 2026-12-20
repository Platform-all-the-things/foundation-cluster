#!/usr/bin/env python3
"""Fail when a client's cloud settings break its compliance-profile.yaml.

  check_compliance.py --profile compliance-profile.yaml --adapters adapters --provider gke --env production [--today YYYY-MM-DD]

The profile is the client's policy; the facts are read from the adapter values the install will use
(global.cloud.region, global.cloud.database.{multiZone,rpoMinutes,rtoMinutes}, global.cloud.keys.*).
Rules: RESIDENCY, MULTI_ZONE_DB, RPO, RTO, KEYS_CMK, KEY_ROTATION, RETENTION_AUDIT, RETENTION_PERSONAL_DATA (global.data.retention.{auditDays,personalDataDays}). A rule is waived only by an exception that names the rule,
a reason, an approver and a future expiry. The local tier is never checked against residency or availability.
Exit 0 ok, 1 violations, 2 the profile itself is invalid.
"""
import argparse, datetime, sys
import yaml

RULES = ("RESIDENCY", "MULTI_ZONE_DB", "RPO", "RTO", "KEYS_CMK", "KEY_ROTATION", "RETENTION_AUDIT", "RETENTION_PERSONAL_DATA")
PROVIDERS = ("gke", "aks", "eks")


def bad_profile(msg):
    print(f"compliance-profile invalid: {msg}", file=sys.stderr)
    sys.exit(2)


def load_profile(path):
    try:
        p = yaml.safe_load(open(path))
    except FileNotFoundError:
        bad_profile(f"{path} not found (supplied by the client config)")
    return load_profile_from(p)


def load_profile_from(p):
    if not isinstance(p, dict) or p.get("version") != 1 or not isinstance(p.get("name"), str) or not p["name"]:
        bad_profile("needs version: 1 and a name")
    res = p.get("residency", {})
    if not isinstance(res.get("enforce", False), bool):
        bad_profile("residency.enforce must be true or false")
    if res.get("enforce"):
        ar = res.get("allowed_regions")
        if not isinstance(ar, dict) or not ar:
            bad_profile("residency.enforce is true but allowed_regions is empty")
        for prov, regions in ar.items():
            if prov not in PROVIDERS or not isinstance(regions, list) or not regions or not all(isinstance(r, str) and r for r in regions):
                bad_profile(f"allowed_regions.{prov} must be a non-empty list of region names for gke, aks or eks")
    av = p.get("availability", {})
    for k in ("rto_minutes", "rpo_minutes"):
        v = av.get(k, {})
        if not isinstance(v, dict) or not all(t in ("staging", "production") and isinstance(n, int) and n > 0 for t, n in v.items()):
            bad_profile(f"availability.{k} must map staging or production to a positive number of minutes")
    keys = p.get("keys", {})
    if keys.get("customer_managed", "optional") not in ("required", "optional"):
        bad_profile("keys.customer_managed must be required or optional")
    if "max_rotation_days" in keys and not (isinstance(keys["max_rotation_days"], int) and 0 < keys["max_rotation_days"] <= 730):
        bad_profile("keys.max_rotation_days must be between 1 and 730")
    ret = p.get("retention", {})
    for k in ("audit_days_min", "personal_data_days_max"):
        if k in ret and not (isinstance(ret[k], int) and not isinstance(ret[k], bool) and 0 < ret[k] <= 36500):
            bad_profile(f"retention.{k} must be a whole number of days between 1 and 36500")
    for e in p.get("exceptions", []) or []:
        if not isinstance(e, dict) or e.get("rule") not in RULES:
            bad_profile(f"exception rule must be one of {', '.join(RULES)}")
    return p


def waived(profile, rule, today, problems):
    for e in profile.get("exceptions", []) or []:
        if e["rule"] != rule:
            continue
        missing = [k for k in ("reason", "approved_by", "expires") if not e.get(k)]
        if missing:
            problems.append(f"{rule}: exception ignored, missing {', '.join(missing)}")
            continue
        try:
            exp = datetime.date.fromisoformat(str(e["expires"]))
        except ValueError:
            problems.append(f"{rule}: exception ignored, expires {e['expires']!r} is not a date")
            continue
        if exp < today:
            problems.append(f"{rule}: exception expired on {exp}")
            continue
        return True
    return False


def check(profile, facts, tier, provider, today):
    problems, notes = [], []
    if tier == "local":
        return problems, ["local tier: residency and availability rules do not apply"]
    cloud = facts.get("global", {}).get("cloud", {})
    db, keys = cloud.get("database", {}) or {}, cloud.get("keys", {}) or {}

    def violate(rule, msg):
        if waived(profile, rule, today, problems):
            notes.append(f"{rule}: waived by an approved exception ({msg})")
        else:
            problems.append(f"{rule}: {msg}")

    res = profile.get("residency", {})
    if res.get("enforce"):
        region = cloud.get("region") or ""
        allowed = res["allowed_regions"].get(provider)
        if not allowed:
            violate("RESIDENCY", f"the profile allows no region for provider {provider}")
        elif region not in allowed:
            violate("RESIDENCY", f"region {region or '(not set)'!r} is outside the allowed list {allowed} for {provider}")
    av = profile.get("availability", {})
    if av.get("multi_zone_database") and not db.get("multiZone"):
        violate("MULTI_ZONE_DB", "the profile needs a multi-zone database; global.cloud.database.multiZone is not true")
    for rule, key, fkey in (("RPO", "rpo_minutes", "rpoMinutes"), ("RTO", "rto_minutes", "rtoMinutes")):
        target = (av.get(key) or {}).get(tier)
        if target is not None:
            have = db.get(fkey)
            if not isinstance(have, int) or have > target:
                violate(rule, f"{tier} needs {key} <= {target}; global.cloud.database.{fkey} is {have!r}")
    kp = profile.get("keys", {})
    if kp.get("customer_managed") == "required" and not keys.get("customerManaged"):
        violate("KEYS_CMK", "customer-managed keys are required; global.cloud.keys.customerManaged is not true")
    mx = kp.get("max_rotation_days")
    if mx and kp.get("customer_managed") == "required":
        rot = keys.get("rotationDays")
        if not isinstance(rot, int) or rot <= 0 or rot > mx:
            violate("KEY_ROTATION", f"rotationDays must be 1..{mx}, got {rot!r}")
    rp = profile.get("retention", {})
    data = ((facts.get("global", {}).get("data", {}) or {}).get("retention", {}) or {})
    if "audit_days_min" in rp:
        have = data.get("auditDays")
        if not isinstance(have, int) or have < rp["audit_days_min"]:
            violate("RETENTION_AUDIT", f"audit records must be kept at least {rp['audit_days_min']} days; global.data.retention.auditDays is {have!r}")
    if "personal_data_days_max" in rp:
        have = data.get("personalDataDays")
        if not isinstance(have, int) or have > rp["personal_data_days_max"]:
            violate("RETENTION_PERSONAL_DATA", f"personal data must be deleted within {rp['personal_data_days_max']} days; global.data.retention.personalDataDays is {have!r}")
    return problems, notes


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--profile", default="compliance-profile.yaml")
    ap.add_argument("--adapters", default="adapters")
    ap.add_argument("--provider", required=True, choices=("local",) + PROVIDERS)
    ap.add_argument("--env", required=True, choices=("local", "staging", "production"))
    ap.add_argument("--today")
    a = ap.parse_args()
    today = datetime.date.fromisoformat(a.today) if a.today else datetime.date.today()
    profile = load_profile(a.profile)
    facts = yaml.safe_load(open(f"{a.adapters}/{a.provider}/values.yaml"))
    problems, notes = check(profile, facts, a.env, a.provider, today)
    for n in notes:
        print(f"note {n}")
    for p in problems:
        print(f"VIOLATION {p}")
    print(f"compliance {profile['name']} {a.provider}/{a.env}: {'FAIL' if problems else 'ok'}")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()

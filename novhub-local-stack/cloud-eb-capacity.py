#!/usr/bin/env python3
"""Read-only report of each NovApi Elastic Beanstalk environment's current and possible
instance count - for sizing the shared OpenSearch cluster's concurrency budget (instances x
the per-instance search limiter). Never writes to AWS. The six target environment names come
from NovApi's own deploy workflow; this repo cannot read the GitHub variable that sets their
real names, so each is matched against what describe-environments actually returns.
"""
import json
import os
import sys

import botocore.session

from cloud_common import sso_login_hint

TARGETS = {
    "swr-dev": ("dev", "swr", "dev"),
    "novai-dev": ("dev", "novai", "dev"),
    "swr-test": ("test", "swr", "test"),
    "novai-test": ("test", "novai", "test"),
    "swr-prod": ("prod", "swr", "prod"),
    "novai-prod": ("prod", "novai", "prod"),
}

TIER_PROFILES = {
    "dev": (os.environ.get("CLOUD_EB_CAPACITY_DEV_PROFILE"), os.environ.get("CLOUD_EB_CAPACITY_DEV_REGION")),
    "test": (os.environ.get("CLOUD_EB_CAPACITY_TEST_PROFILE"), os.environ.get("CLOUD_EB_CAPACITY_TEST_REGION")),
    "prod": (os.environ.get("CLOUD_EB_CAPACITY_PROD_PROFILE"), os.environ.get("CLOUD_EB_CAPACITY_PROD_REGION")),
}

# cloud-env.env key names per tier - named explicitly in "no profile configured" output so the
# owner knows exactly what to set, never a guessed profile value.
PROFILE_KEY = {"dev": "DEV_AWS_PROFILE", "test": "TEST_AWS_PROFILE", "prod": "PROD_AWS_PROFILE"}
REGION_KEY = {"dev": "DEV_AWS_REGION", "test": "TEST_AWS_REGION", "prod": "PROD_AWS_REGION"}


def list_environments(profile, region):
    """Returns (environments, error) - error is a printable reason, never a raised exception."""
    try:
        session = botocore.session.Session(profile=profile)
        eb = session.create_client("elasticbeanstalk", region_name=region)
        environments = []
        next_token = None
        while True:
            kwargs = {"NextToken": next_token} if next_token else {}
            resp = eb.describe_environments(IncludeDeleted=False, **kwargs)
            environments.extend(resp.get("Environments", []))
            next_token = resp.get("NextToken")
            if not next_token:
                break
        return environments, None
    except Exception as e:
        return [], f"{type(e).__name__}: {e}{sso_login_hint(e, profile)}"


def instance_type_from_settings(option_settings):
    by_namespace_option = {(o["Namespace"], o["OptionName"]): o.get("Value") for o in option_settings}
    value = by_namespace_option.get(("aws:autoscaling:launchconfiguration", "InstanceType"))
    if value:
        return value
    # Newer EB platforms configure instance type(s) here instead - a comma list when the
    # environment allows more than one type.
    value = by_namespace_option.get(("aws:ec2:instances", "InstanceTypes"))
    if not value:
        return "unknown"
    types = [t.strip() for t in value.split(",") if t.strip()]
    return types[0] + (" (+ more)" if len(types) > 1 else "")


def describe_one(session, region, env):
    name = env["EnvironmentName"]
    application_name = env["ApplicationName"]
    row = {
        "environment_name": name,
        "application_name": application_name,
        "cname": env.get("CNAME"),
        "health": env.get("Health"),
        "health_status": env.get("HealthStatus"),
    }
    eb = session.create_client("elasticbeanstalk", region_name=region)

    asg_names = []
    try:
        resources = eb.describe_environment_resources(EnvironmentName=name)["EnvironmentResources"]
        row["instance_count"] = len(resources.get("Instances", []))
        row["behind_load_balancer"] = bool(resources.get("LoadBalancers"))
        asg_names = [a["Name"] for a in resources.get("AutoScalingGroups", [])]
    except Exception as e:
        row["instance_count_error"] = f"{type(e).__name__}: {e}"

    if asg_names:
        try:
            autoscaling = session.create_client("autoscaling", region_name=region)
            groups = autoscaling.describe_auto_scaling_groups(AutoScalingGroupNames=asg_names)["AutoScalingGroups"]
            if groups:
                row["asg_min"] = groups[0].get("MinSize")
                row["asg_max"] = groups[0].get("MaxSize")
                row["asg_desired"] = groups[0].get("DesiredCapacity")
        except Exception as e:
            row["asg_error"] = f"{type(e).__name__}: {e}"
    else:
        row["asg_error"] = "no Auto Scaling group reported for this environment"

    try:
        settings = eb.describe_configuration_settings(ApplicationName=application_name, EnvironmentName=name)
        option_settings = settings["ConfigurationSettings"][0]["OptionSettings"]
        row["instance_type"] = instance_type_from_settings(option_settings)
    except Exception as e:
        row["instance_type_error"] = f"{type(e).__name__}: {e}"

    return row


def matches_target(env, brand, tier_token):
    haystacks = [(env.get("EnvironmentName") or "").lower(), (env.get("CNAME") or "").lower()]
    return any(brand in h and tier_token in h for h in haystacks)


def target_for(tier, env):
    for target_name, (target_tier, brand, tier_token) in TARGETS.items():
        if target_tier == tier and matches_target(env, brand, tier_token):
            return target_name
    return None


def main():
    tier_environments = {}
    tiers_needed = {tier for tier, _brand, _tier_token in TARGETS.values()}
    for tier in tiers_needed:
        profile, region = TIER_PROFILES.get(tier, (None, None))
        if not profile:
            tier_environments[tier] = ([], f"no AWS profile configured for '{tier}' - set {PROFILE_KEY[tier]} in cloud-env.env", region, profile)
            continue
        if not region:
            tier_environments[tier] = ([], f"no AWS region configured for '{tier}' - set {REGION_KEY[tier]} in cloud-env.env", region, profile)
            continue
        environments, error = list_environments(profile, region)
        tier_environments[tier] = (environments, error, region, profile)

    report = {"tiers": {}, "environments": [], "matched": {}, "unmatched": []}
    for tier, (environments, error, region, profile) in tier_environments.items():
        report["tiers"][tier] = {
            "profile": profile, "region": region,
            "environment_count": None if error else len(environments),
            "error": error,
        }

    sessions_by_tier = {}
    for tier, (environments, error, region, profile) in tier_environments.items():
        if error or not environments:
            continue
        sessions_by_tier[tier] = botocore.session.Session(profile=profile)
        for env in environments:
            row = describe_one(sessions_by_tier[tier], region, env)
            row["tier"] = tier
            row["target"] = target_for(tier, env) or "-"
            report["environments"].append(row)

    for target_name, (tier, _brand, _tier_token) in TARGETS.items():
        _environments, error, _region, _profile = tier_environments[tier]
        if error:
            report["matched"][target_name] = {"error": f"no access ({tier}): {error}"}
            continue
        rows = [r for r in report["environments"] if r["tier"] == tier and r["target"] == target_name]
        if rows:
            report["matched"][target_name] = {"environments": rows}
        else:
            names_in_tier = [r["environment_name"] for r in report["environments"] if r["tier"] == tier]
            report["unmatched"].append({"target": target_name, "tier": tier, "environments_in_tier": names_in_tier})

    print(json.dumps(report, indent=2))

    print("\n[RESULT] Every reachable EB environment (target is this script's own guess, '-' if none matched):",
          file=sys.stderr)
    print(f"{'tier':<6} {'target':<12} {'name':<28} {'cname':<40} {'health':<9} "
          f"{'instances':>9} {'asg min/max/desired':>20}  {'type':<16} {'behind LB'}", file=sys.stderr)
    for row in report["environments"]:
        asg = f"{row.get('asg_min', '?')}/{row.get('asg_max', '?')}/{row.get('asg_desired', '?')}"
        lb = "yes" if row.get("behind_load_balancer") else "no" if "behind_load_balancer" in row else "?"
        print(f"{row['tier']:<6} {row['target']:<12} {row.get('environment_name', '?'):<28} "
              f"{row.get('cname') or '?':<40} {row.get('health') or '?':<9} "
              f"{row.get('instance_count', '?'):>9} {asg:>20}  {row.get('instance_type', '?'):<16} {lb}",
              file=sys.stderr)

    print("\n[RESULT] Target match status:", file=sys.stderr)
    for target_name in TARGETS:
        entry = report["matched"].get(target_name, {})
        if entry.get("error"):
            print(f"  {target_name:<12} {entry['error']}", file=sys.stderr)
            continue
        if entry.get("environments"):
            names = ", ".join(r["environment_name"] for r in entry["environments"])
            print(f"  {target_name:<12} matched: {names}", file=sys.stderr)
            continue
        unmatched = next(u for u in report["unmatched"] if u["target"] == target_name)
        names_in_tier = unmatched["environments_in_tier"]
        if names_in_tier:
            print(f"  {target_name:<12} not matched - environments found in '{unmatched['tier']}': "
                  f"{', '.join(names_in_tier)}", file=sys.stderr)
        else:
            print(f"  {target_name:<12} not matched - no environments found in '{unmatched['tier']}'",
                  file=sys.stderr)

    print("\n[INFO] Commands to run this for real (AWS SSO needs your own browser):", file=sys.stderr)
    for tier, (environments, error, region, profile) in tier_environments.items():
        if profile:
            print(f"  aws sso login --profile {profile}", file=sys.stderr)
    print("  ./cloud-eb-capacity.sh", file=sys.stderr)


if __name__ == "__main__":
    main()

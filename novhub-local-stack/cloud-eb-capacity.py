#!/usr/bin/env python3
"""Read-only report of each NovApi Elastic Beanstalk environment's current and possible
instance count, its load balancer's idle timeout, and its platform (Node.js version) - for
sizing the shared OpenSearch cluster's concurrency budget (instances x the per-instance
search limiter), checking whether a slow request outlives the load balancer before the app
returns, and checking the server's Node.js version against what the app code requires. Never
writes to AWS. The six target environment names come from NovApi's own deploy workflow; this
repo cannot read the GitHub variable that sets their real names, so each is matched against
what describe-environments actually returns.

Each target's AWS profile is fixed in TARGET_PROFILE below, read from aws-profiles.conf.
Targets sharing a profile are listed and described once.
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

# Names copied from aws-profiles.conf; swr-dev uses the swr-staging profile.
TARGET_PROFILE = {
    "swr-dev": "swr-staging",
    "novai-dev": "novai-dev",
    "swr-test": "swr-test",
    "novai-test": "novai-test",
    "swr-prod": "swr-prod",
    "novai-prod": "novai-prod",
}
# Set by cloud-eb-capacity.sh: aws-profiles.conf's DEFAULT_REGION, or --region to override.
REGION = os.environ.get("CLOUD_EB_CAPACITY_REGION")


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


def load_balancer_idle_timeout(session, region, lb_names):
    """Returns (idle_timeout_seconds, error) for lb_names[0] - never raises, and assumes
    lb_names is non-empty. An ARN identifies an ALB/NLB (elbv2); a plain name a Classic ELB (elb).
    """
    identifier = lb_names[0]
    try:
        if identifier.startswith("arn:"):
            elbv2 = session.create_client("elbv2", region_name=region)
            attrs = elbv2.describe_load_balancer_attributes(LoadBalancerArn=identifier)["Attributes"]
            for a in attrs:
                if a["Key"] == "idle_timeout.timeout_seconds":
                    return int(a["Value"]), None
            return None, "idle_timeout.timeout_seconds not reported (Network Load Balancers have none)"
        elb = session.create_client("elb", region_name=region)
        attrs = elb.describe_load_balancer_attributes(LoadBalancerName=identifier)["LoadBalancerAttributes"]
        return attrs["ConnectionSettings"]["IdleTimeout"], None
    except Exception as e:
        return None, f"{type(e).__name__}: {e}"


def describe_one(session, region, env):
    name = env["EnvironmentName"]
    application_name = env["ApplicationName"]
    row = {
        "environment_name": name,
        "application_name": application_name,
        "cname": env.get("CNAME"),
        "health": env.get("Health"),
        "health_status": env.get("HealthStatus"),
        "platform": env.get("PlatformArn") or env.get("SolutionStackName") or "unknown",
    }
    eb = session.create_client("elasticbeanstalk", region_name=region)

    asg_names = []
    lb_names = []
    try:
        resources = eb.describe_environment_resources(EnvironmentName=name)["EnvironmentResources"]
        row["instance_count"] = len(resources.get("Instances", []))
        lb_names = [lb["Name"] for lb in resources.get("LoadBalancers", [])]
        row["behind_load_balancer"] = bool(lb_names)
        asg_names = [a["Name"] for a in resources.get("AutoScalingGroups", [])]
    except Exception as e:
        row["instance_count_error"] = f"{type(e).__name__}: {e}"

    if lb_names:
        idle_timeout, lb_error = load_balancer_idle_timeout(session, region, lb_names)
        if lb_error:
            row["lb_idle_timeout_error"] = lb_error
        else:
            row["lb_idle_timeout_s"] = idle_timeout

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


# Confirmed alias: novai-dev's real environment name uses "cat-dev", not "novai"+"dev".
TARGET_ALIASES = {"novai-dev": "cat-dev"}


def target_for(tier, env):
    haystacks = [(env.get("EnvironmentName") or "").lower(), (env.get("CNAME") or "").lower()]
    for target_name, (target_tier, brand, tier_token) in TARGETS.items():
        if target_tier != tier:
            continue
        if matches_target(env, brand, tier_token):
            return target_name
        alias = TARGET_ALIASES.get(target_name)
        if alias and any(alias in h for h in haystacks):
            return target_name
    return None


def main():
    # Group targets sharing a profile so that account is only listed and described once.
    account_targets = {}
    for target_name, (tier, _brand, _tier_token) in TARGETS.items():
        account_targets.setdefault((TARGET_PROFILE[target_name], tier), []).append(target_name)

    report = {"accounts": [], "environments": [], "matched": {}, "unmatched": []}
    account_results = {}
    for (profile, tier), target_names in account_targets.items():
        if not REGION:
            error = "DEFAULT_REGION missing from aws-profiles.conf"
            environments = []
        else:
            environments, error = list_environments(profile, REGION)
        account_results[(profile, tier)] = (environments, error)
        report["accounts"].append({
            "targets": target_names, "profile": profile, "tier": tier,
            "environment_count": None if error else len(environments),
            "error": error,
        })

    for (profile, tier), target_names in account_targets.items():
        environments, error = account_results[(profile, tier)]
        if error or not environments:
            continue
        session = botocore.session.Session(profile=profile)
        for env in environments:
            row = describe_one(session, REGION, env)
            row["tier"] = tier
            row["target"] = target_for(tier, env) or "-"
            row["account_targets"] = target_names
            report["environments"].append(row)

    for target_name, (tier, _brand, _tier_token) in TARGETS.items():
        profile = TARGET_PROFILE[target_name]
        _environments, error = account_results[(profile, tier)]
        if error:
            report["matched"][target_name] = {"error": error}
            continue
        rows = [r for r in report["environments"] if r["target"] == target_name]
        if rows:
            report["matched"][target_name] = {"environments": rows}
        else:
            names_in_account = [r["environment_name"] for r in report["environments"]
                                 if target_name in r["account_targets"]]
            report["unmatched"].append({"target": target_name, "environments_in_account": names_in_account})

    print(json.dumps(report, indent=2))

    print("\n[RESULT] Every reachable EB environment (target is this script's own guess, '-' if none matched):",
          file=sys.stderr)
    print(f"{'tier':<6} {'target':<12} {'name':<28} {'cname':<40} {'health':<9} "
          f"{'instances':>9} {'asg min/max/desired':>20}  {'type':<16} {'behind LB':<9} "
          f"{'idle timeout(s)':<16} {'platform'}",
          file=sys.stderr)
    for row in report["environments"]:
        asg = f"{row.get('asg_min', '?')}/{row.get('asg_max', '?')}/{row.get('asg_desired', '?')}"
        lb = "yes" if row.get("behind_load_balancer") else "no" if "behind_load_balancer" in row else "?"
        if "lb_idle_timeout_s" in row:
            idle_timeout = str(row["lb_idle_timeout_s"])
        elif "lb_idle_timeout_error" in row:
            idle_timeout = row["lb_idle_timeout_error"]
        else:
            idle_timeout = "-"
        print(f"{row['tier']:<6} {row['target']:<12} {row.get('environment_name', '?'):<28} "
              f"{row.get('cname') or '?':<40} {row.get('health') or '?':<9} "
              f"{row.get('instance_count', '?'):>9} {asg:>20}  {row.get('instance_type', '?'):<16} {lb:<9} "
              f"{idle_timeout:<16} {row.get('platform', '?')}",
              file=sys.stderr)

    print("\n[RESULT] Target match status:", file=sys.stderr)
    for target_name in TARGETS:
        profile = TARGET_PROFILE[target_name]
        entry = report["matched"].get(target_name, {})
        if entry.get("error"):
            print(f"  {target_name:<12} {entry['error']}", file=sys.stderr)
            continue
        if entry.get("environments"):
            names = ", ".join(r["environment_name"] for r in entry["environments"])
            print(f"  {target_name:<12} matched: {names}", file=sys.stderr)
            continue
        unmatched = next(u for u in report["unmatched"] if u["target"] == target_name)
        names_in_account = unmatched["environments_in_account"]
        where = f"{profile} ({REGION})"
        if names_in_account:
            print(f"  {target_name:<12} not matched - environments found in {where}: "
                  f"{', '.join(names_in_account)}", file=sys.stderr)
        else:
            print(f"  {target_name:<12} not matched - no environments found in {where}",
                  file=sys.stderr)

    print("\n[INFO] Commands to run this for real (AWS SSO needs your own browser):", file=sys.stderr)
    profiles_used = {profile for (profile, _tier) in account_targets if profile}
    for profile in sorted(profiles_used):
        print(f"  aws sso login --profile {profile}", file=sys.stderr)
    print("  ./cloud-eb-capacity.sh", file=sys.stderr)


if __name__ == "__main__":
    main()

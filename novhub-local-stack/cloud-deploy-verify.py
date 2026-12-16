#!/usr/bin/env python3
"""Read-only check of whether NovApi's dev Elastic Beanstalk environment is running the
application version its deploy pipeline built from origin/main. Never writes to AWS.

Prints the environment's own VersionLabel (EB's name for the deployed build - this repo has
not independently confirmed its format: NovApi's dev deploy pipeline was not available to
read, so whether it embeds a plain git SHA, a tagged version, or something else is unverified
here) alongside the origin/main SHA given on argv, and reports whether the SHA appears inside
VersionLabel. A VersionLabel with no SHA-shaped substring at all is reported as unverified, not
as a non-match - this script does not guess at an unconfirmed deploy convention.

Scope: "novai-dev" only (TARGETS below) - SWR dropped for this check, per the owner's current
priority; novai-test/novai-prod/swr-* are not queried.
"""
import json
import re
import sys

import botocore.session

from cloud_common import sso_login_hint

# novai-dev only (see module docstring). Keyed the same way as cloud-eb-capacity.py's TARGETS,
# so this stays recognizable if it ever needs the other five targets back.
TARGETS = {
    "novai-dev": ("dev", "novai", "dev"),
}
TARGET_PROFILE = {
    "novai-dev": "novai-dev",
}
# Confirmed alias (cloud-eb-capacity.py): novai-dev's real environment name uses "cat-dev",
# not "novai"+"dev".
TARGET_ALIASES = {"novai-dev": "cat-dev"}

SHA_RE = re.compile(r"[0-9a-f]{7,40}")


def list_environments(profile, region):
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


def matches_target(env, brand, tier_token, alias=None):
    haystacks = [(env.get("EnvironmentName") or "").lower(), (env.get("CNAME") or "").lower()]
    if any(brand in h and tier_token in h for h in haystacks):
        return True
    return bool(alias) and any(alias in h for h in haystacks)


def main():
    if len(sys.argv) != 3 or sys.argv[1] in ("-h", "--help"):
        print(f"Usage: {sys.argv[0]} REGION ORIGIN_MAIN_SHA", file=sys.stderr)
        sys.exit(2)
    region, main_sha = sys.argv[1], sys.argv[2]
    main_sha_short = main_sha[:7]

    target_name = "novai-dev"
    tier, brand, tier_token = TARGETS[target_name]
    profile = TARGET_PROFILE[target_name]

    environments, error = list_environments(profile, region)
    result = {"target": target_name, "profile": profile, "region": region, "main_sha": main_sha}

    if error:
        result["checked"] = False
        result["reason"] = error
        print(json.dumps(result, indent=2))
        sys.exit(1)

    alias = TARGET_ALIASES.get(target_name)
    matches = [e for e in environments if matches_target(e, brand, tier_token, alias)]
    if not matches:
        result["checked"] = False
        result["reason"] = (
            f"no environment in {profile} ({region}) matched brand={brand!r} tier={tier_token!r}; "
            f"environments present: {[e.get('EnvironmentName') for e in environments]}"
        )
        print(json.dumps(result, indent=2))
        sys.exit(1)
    if len(matches) > 1:
        result["checked"] = False
        result["reason"] = f"{len(matches)} environments matched, expected 1: " \
            f"{[e.get('EnvironmentName') for e in matches]}"
        print(json.dumps(result, indent=2))
        sys.exit(1)

    env = matches[0]
    version_label = env.get("VersionLabel") or ""
    result.update({
        "checked": True,
        "environment_name": env.get("EnvironmentName"),
        "cname": env.get("CNAME"),
        "version_label": version_label,
        "version_label_format_confirmed": False,
    })

    sha_in_label = main_sha_short in version_label or main_sha in version_label
    found_shas = SHA_RE.findall(version_label)
    if sha_in_label:
        result["match"] = "yes"
    elif found_shas:
        result["match"] = "no"
        result["version_label_shas_found"] = found_shas
    else:
        result["match"] = "unverified"
        result["reason"] = (
            "VersionLabel has no SHA-shaped substring and NovApi's dev deploy convention for "
            "VersionLabel is unconfirmed - cannot say whether this is a match or not"
        )

    print(json.dumps(result, indent=2))
    sys.exit(0 if result["match"] == "yes" else 1)


if __name__ == "__main__":
    main()

#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-eb-capacity.sh

Read-only: reports each NovApi Elastic Beanstalk environment's current and
possible instance count (health, instance count, Auto Scaling group
Min/Max/Desired, instance type, whether it sits behind a load balancer) -
for sizing the shared OpenSearch cluster's concurrency budget (instances x
the per-instance search limiter). Never writes to AWS or anything else.

Prints a row for EVERY EB environment visible to whichever of DEV_AWS_PROFILE
/ TEST_AWS_PROFILE / PROD_AWS_PROFILE (cloud-env.env) can reach them -
capacity numbers never depend on guessing a name right. Each row also carries
this script's best guess at which of the six NovApi targets (swr-dev,
novai-dev, swr-test, novai-test, swr-prod, novai-prod) it is, by environment
name/CNAME, since the real names come from a GitHub Actions variable this
repo cannot read; "-" means no guess matched. A target with no guess still
lists every environment name found in its tier, to match by eye. This repo's
cloud-env.env has no PROD_AWS_PROFILE/PROD_AWS_REGION today, so prod is
reported as no access (naming those two key names) unless it happens to be
visible from a dev/test account.

Needs AWS SSO sign-in first, per profile this run uses (also printed at
the end of its own output):

  aws sso login --profile <profile>

Region and profile come from cloud-env.env (git-ignored, auto-created from
the committed cloud-env.env.example) - never the ambient shell environment.
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ensure_cloud_env_config
require_aws_credentials_file_0600

VENV_DIR="$NOVHUB_ROOT/.venv"
if [ -d "$VENV_DIR" ]; then
  log "already exists: $VENV_DIR"
else
  python3 -m venv "$VENV_DIR"
  log "created: $VENV_DIR"
fi
"$VENV_DIR/bin/pip" install -q -r "$NOVHUB_ROOT/requirements.txt"

export CLOUD_EB_CAPACITY_DEV_PROFILE="$(cloud_env_get DEV_AWS_PROFILE)"
export CLOUD_EB_CAPACITY_DEV_REGION="$(cloud_env_get DEV_AWS_REGION)"
export CLOUD_EB_CAPACITY_TEST_PROFILE="$(cloud_env_get TEST_AWS_PROFILE)"
export CLOUD_EB_CAPACITY_TEST_REGION="$(cloud_env_get TEST_AWS_REGION)"
# PROD_AWS_PROFILE/PROD_AWS_REGION are not in cloud-env.env.example - this repo has no prod
# profile today. cloud_env_get returns empty for a key that isn't there, which is exactly the
# "no profile configured for prod" case the .py reports; add the two keys locally to use one.
export CLOUD_EB_CAPACITY_PROD_PROFILE="$(cloud_env_get PROD_AWS_PROFILE)"
export CLOUD_EB_CAPACITY_PROD_REGION="$(cloud_env_get PROD_AWS_REGION)"

exec "$VENV_DIR/bin/python" "$NOVHUB_ROOT/cloud-eb-capacity.py"

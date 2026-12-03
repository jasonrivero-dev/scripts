#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: cloud-eb-capacity.sh [--region REGION]

Read-only: reports each NovApi Elastic Beanstalk environment's current and
possible instance count (health, instance count, Auto Scaling group
Min/Max/Desired, instance type, whether it sits behind a load balancer, that
load balancer's idle timeout in seconds, and its platform/solution stack, for
example "Node.js 18 running on 64bit Amazon Linux 2023") - for sizing the
shared OpenSearch cluster's concurrency budget (instances x the per-instance
search limiter), checking whether a slow request outlives the load balancer,
and checking the server's Node.js version against what the app code requires.
Never writes to AWS or anything else.

Prints a row for EVERY EB environment visible to whichever target profile
can reach them - capacity numbers never depend on guessing a name right.
Each row also carries this script's best guess at which of the six NovApi
targets (swr-dev, novai-dev, swr-test, novai-test, swr-prod, novai-prod) it
is, by environment name/CNAME, since the real names come from a GitHub
Actions variable this repo cannot read; "-" means no guess matched. A target
with no guess still lists every environment name found in its account.

Profile per target is fixed in cloud-eb-capacity.py's TARGET_PROFILE table,
read from aws-profiles.conf; swr-dev uses the swr-staging profile.
Region is aws-profiles.conf's DEFAULT_REGION, for every target in this run.

  --region REGION   Overrides the region for this run only, for every
                     target. Does not change aws-profiles.conf.

Needs AWS SSO sign-in first, per profile this run uses (also printed at
the end of its own output):

  aws sso login --profile <profile>
USAGE
}

CLOUD_EB_CAPACITY_REGION=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --region)
      CLOUD_EB_CAPACITY_REGION="${2:-}"
      [ -n "$CLOUD_EB_CAPACITY_REGION" ] || { error "--region needs a value"; exit 1; }
      shift 2
      ;;
    *)
      error "unknown argument: $1"
      exit 1
      ;;
  esac
done

require_aws_credentials_file_0600

if [ -z "$CLOUD_EB_CAPACITY_REGION" ]; then
  AWS_PROFILES_CONF="$NOVHUB_ROOT/aws-profiles.conf"
  [ -f "$AWS_PROFILES_CONF" ] || { error "not found: $AWS_PROFILES_CONF"; exit 1; }
  CLOUD_EB_CAPACITY_REGION="$(grep -E '^DEFAULT_REGION=' "$AWS_PROFILES_CONF" | cut -d= -f2-)" || true
  [ -n "$CLOUD_EB_CAPACITY_REGION" ] || { error "DEFAULT_REGION missing from $AWS_PROFILES_CONF"; exit 1; }
fi
export CLOUD_EB_CAPACITY_REGION

VENV_DIR="$NOVHUB_ROOT/.venv"
if [ -d "$VENV_DIR" ]; then
  log "already exists: $VENV_DIR" >&2
else
  python3 -m venv "$VENV_DIR"
  log "created: $VENV_DIR" >&2
fi
"$VENV_DIR/bin/pip" install -q -r "$NOVHUB_ROOT/requirements.txt" >&2

exec "$VENV_DIR/bin/python" "$NOVHUB_ROOT/cloud-eb-capacity.py"

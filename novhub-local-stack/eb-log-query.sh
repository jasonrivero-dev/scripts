#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: eb-log-query.sh --profile PROFILE --environment NAME --start "TIME" --end "TIME" [options]
       eb-log-query.sh --profile PROFILE --environment NAME --list-groups
       eb-log-query.sh --profile PROFILE --environment NAME --events --start "TIME" --end "TIME"

Read-only: queries one Elastic Beanstalk environment's CloudWatch Logs, or its
EB environment events, for a UTC time window. Never writes to AWS.

Required:
  --profile PROFILE     AWS profile to use (see aws-profiles.conf; also the
                         profile named in cloud-eb-capacity.py's TARGET_PROFILE
                         for a given target).
  --environment NAME    EB environment name, e.g. novapp-env-cat-dev-us-west-2
                         (cloud-eb-capacity.sh's report names these per target).

Modes (pick at most one; default is a log query):
  --list-groups          List this environment's CloudWatch log groups and
                         exit. Run this first: confirms log streaming is on,
                         and shows which log paths exist.
  --events               Query EB environment events instead of logs (deploys,
                         restarts, instance replacements). --start/--end
                         required; --log-path and --filter are ignored.

Log query options (default mode):
  --start "TIME"         UTC start, e.g. "2026-12-10 22:54:00".
  --end "TIME"           UTC end, same format.
  --log-path PATH        Log group suffix under /aws/elasticbeanstalk/<environment>/
                         (default: var/log/web.stdout.log). Other paths seen in
                         practice: var/log/eb-engine.log, var/log/eb-hooks.log,
                         var/log/httpd/access_log, var/log/httpd/error_log,
                         var/log/nginx/access.log, var/log/nginx/error.log,
                         environment-health.log. --list-groups shows what
                         actually exists for this environment.
  --filter 'PATTERN'     CloudWatch Logs filter pattern (default: every line,
                         which can be long - redirect to --out). Plain
                         substring: '"some text"'. OR several terms:
                         '?"term one" ?"term two"'.

Other options:
  --region REGION        Overrides aws-profiles.conf's DEFAULT_REGION for this
                         run only.
  --out FILE             Write JSON output to FILE (chmod 600) instead of
                         stdout.
  -h, --help             Show this help and exit.

--events uses the same --start/--end values, converted to the format EB's API
expects; both modes read the same window the same way.

Needs AWS SSO sign-in first for PROFILE:
  aws sso login --profile PROFILE
(or --sso-session novarc, for profiles that share the novarc SSO session -
see aws-profiles.conf).

Examples:
  # 1. Confirm log streaming is on and see what log paths exist:
  ./eb-log-query.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \\
    --list-groups

  # 2. Pull app stdout/stderr for a window, filtered to specific strings:
  ./eb-log-query.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \\
    --start "2026-12-10 22:54:00" --end "2026-12-10 22:55:30" \\
    --filter '?"OpenSearch Error" ?"CredentialsProviderError"' --out /tmp/res.txt

  # 3. Check for a deploy/restart around the same window:
  ./eb-log-query.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \\
    --events --start "2026-12-10 22:53:00" --end "2026-12-10 22:55:30"
USAGE
}

PROFILE=""
ENVIRONMENT=""
REGION=""
START=""
END=""
LOG_PATH="var/log/web.stdout.log"
FILTER=""
OUT=""
MODE="query"

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --profile) PROFILE="${2:-}"; shift 2 ;;
    --environment) ENVIRONMENT="${2:-}"; shift 2 ;;
    --region) REGION="${2:-}"; shift 2 ;;
    --start) START="${2:-}"; shift 2 ;;
    --end) END="${2:-}"; shift 2 ;;
    --log-path) LOG_PATH="${2:-}"; shift 2 ;;
    --filter) FILTER="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --list-groups) MODE="list-groups"; shift ;;
    --events) MODE="events"; shift ;;
    *) error "unknown argument: $1"; exit 1 ;;
  esac
done

[ -n "$PROFILE" ] || { error "--profile is required"; exit 1; }
[ -n "$ENVIRONMENT" ] || { error "--environment is required"; exit 1; }
if [ "$MODE" != "list-groups" ]; then
  [ -n "$START" ] || { error "--start is required (unless --list-groups)"; exit 1; }
  [ -n "$END" ] || { error "--end is required (unless --list-groups)"; exit 1; }
fi

require_aws_credentials_file_0600

if [ -z "$REGION" ]; then
  AWS_PROFILES_CONF="$NOVHUB_ROOT/aws-profiles.conf"
  [ -f "$AWS_PROFILES_CONF" ] || { error "not found: $AWS_PROFILES_CONF"; exit 1; }
  REGION="$(grep -E '^DEFAULT_REGION=' "$AWS_PROFILES_CONF" | cut -d= -f2-)" || true
  [ -n "$REGION" ] || { error "DEFAULT_REGION missing from $AWS_PROFILES_CONF"; exit 1; }
fi

run_aws() {
  if [ -n "$OUT" ]; then
    mkdir -p "$(dirname "$OUT")"
    "$@" > "$OUT"
    chmod 600 "$OUT"
    log "wrote: $OUT"
  else
    "$@"
  fi
}

case "$MODE" in
  list-groups)
    run_aws aws logs describe-log-groups \
      --profile "$PROFILE" --region "$REGION" \
      --log-group-name-prefix "/aws/elasticbeanstalk/${ENVIRONMENT}"
    ;;

  events)
    START_ISO="$(date -u -d "$START" +%Y-%m-%dT%H:%M:%SZ)" \
      || { error "invalid --start value: $START"; exit 1; }
    END_ISO="$(date -u -d "$END" +%Y-%m-%dT%H:%M:%SZ)" \
      || { error "invalid --end value: $END"; exit 1; }
    run_aws aws elasticbeanstalk describe-events \
      --profile "$PROFILE" --region "$REGION" \
      --environment-name "$ENVIRONMENT" \
      --start-time "$START_ISO" --end-time "$END_ISO" \
      --query 'Events[].{time:EventDate,severity:Severity,message:Message}' \
      --output json
    ;;

  query)
    START_MS="$(date -u -d "$START" +%s%3N)" \
      || { error "invalid --start value: $START"; exit 1; }
    END_MS="$(date -u -d "$END" +%s%3N)" \
      || { error "invalid --end value: $END"; exit 1; }
    LOG_GROUP="/aws/elasticbeanstalk/${ENVIRONMENT}/${LOG_PATH}"
    aws_args=(aws logs filter-log-events
      --profile "$PROFILE" --region "$REGION"
      --log-group-name "$LOG_GROUP"
      --start-time "$START_MS" --end-time "$END_MS"
      --query 'events[].{stream:logStreamName,time:timestamp,message:message}'
      --output json)
    if [ -n "$FILTER" ]; then
      aws_args+=(--filter-pattern "$FILTER")
    fi
    run_aws "${aws_args[@]}"
    ;;
esac

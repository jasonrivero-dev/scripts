#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: eb-log-sweep.sh --profile PROFILE --environment NAME --start "TIME" \\
         --end "TIME" --filter 'PATTERN' --out-dir DIR [--region REGION]

Read-only: finds which of an Elastic Beanstalk environment's CloudWatch log
groups actually have data in a UTC time window, then re-queries only those
groups with the given filter pattern. Wraps eb-log-query.sh - never writes to
AWS, and never calls AWS directly itself (every call goes through
eb-log-query.sh).

Use this instead of eb-log-query.sh directly when you don't know which log
path (var/log/web.stdout.log, eb-engine.log, httpd/error_log, ...) a given
error actually lands in.

Required:
  --profile PROFILE     AWS profile to use (see aws-profiles.conf).
  --environment NAME    EB environment name, e.g. novapp-env-cat-dev-us-west-2.
  --start "TIME"         UTC start, e.g. "2026-12-16 20:28:00".
  --end "TIME"           UTC end, same format.
  --filter 'PATTERN'     CloudWatch Logs filter pattern to apply to any log
                         group that has content in the window (same syntax as
                         eb-log-query.sh --filter).
  --out-dir DIR          Directory to write one JSON file per log group that
                         has content: <out-dir>/eb-sweep-<log-path-with-dashes>.json
                         (chmod 600, same as eb-log-query.sh --out). A group
                         with no content in the window is skipped - no file.

Other options:
  --region REGION        Overrides aws-profiles.conf's DEFAULT_REGION.
  -h, --help             Show this help and exit.

Needs AWS SSO sign-in first for PROFILE:
  aws sso login --profile PROFILE

Example:
  ./eb-log-sweep.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \\
    --start "2026-12-16 20:28:00" --end "2026-12-16 20:30:30" \\
    --filter '?"weld_stats/batch" ?"reportHttpError" ?"CredentialsProviderError" ?"OpenSearch" ?"ETIMEDOUT" ?"timeout" ?"OutOfMemory" ?"memory"' \\
    --out-dir /home/jasonrivero/dev/presentations/novhub-local-stack/perf-results/today
USAGE
}

PROFILE=""
ENVIRONMENT=""
REGION=""
START=""
END=""
FILTER=""
OUT_DIR=""

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --profile) PROFILE="${2:-}"; shift 2 ;;
    --environment) ENVIRONMENT="${2:-}"; shift 2 ;;
    --region) REGION="${2:-}"; shift 2 ;;
    --start) START="${2:-}"; shift 2 ;;
    --end) END="${2:-}"; shift 2 ;;
    --filter) FILTER="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    *) error "unknown argument: $1"; exit 1 ;;
  esac
done

[ -n "$PROFILE" ] || { error "--profile is required"; exit 1; }
[ -n "$ENVIRONMENT" ] || { error "--environment is required"; exit 1; }
[ -n "$START" ] || { error "--start is required"; exit 1; }
[ -n "$END" ] || { error "--end is required"; exit 1; }
[ -n "$FILTER" ] || { error "--filter is required"; exit 1; }
[ -n "$OUT_DIR" ] || { error "--out-dir is required"; exit 1; }

region_args=()
[ -n "$REGION" ] && region_args=(--region "$REGION")

mkdir -p "$OUT_DIR"

log "listing log groups for $ENVIRONMENT"
GROUPS_JSON="$("$SCRIPT_DIR/eb-log-query.sh" --profile "$PROFILE" --environment "$ENVIRONMENT" "${region_args[@]}" --list-groups)"

LOG_GROUP_PREFIX="/aws/elasticbeanstalk/${ENVIRONMENT}/"
mapfile -t LOG_PATHS < <(printf '%s' "$GROUPS_JSON" | LOG_GROUP_PREFIX="$LOG_GROUP_PREFIX" python3 -c "
import json, os, sys
prefix = os.environ['LOG_GROUP_PREFIX']
data = json.load(sys.stdin)
for g in data.get('logGroups', []):
    name = g.get('logGroupName', '')
    if name.startswith(prefix):
        print(name[len(prefix):])
")

if [ "${#LOG_PATHS[@]}" -eq 0 ]; then
  error "no log groups found under $LOG_GROUP_PREFIX - log streaming may be disabled for this environment"
  exit 1
fi

log "found ${#LOG_PATHS[@]} log group(s); probing each for content in the window"

for log_path in "${LOG_PATHS[@]}"; do
  sanity_json="$("$SCRIPT_DIR/eb-log-query.sh" --profile "$PROFILE" --environment "$ENVIRONMENT" "${region_args[@]}" \
    --start "$START" --end "$END" --log-path "$log_path")"
  count="$(printf '%s' "$sanity_json" | python3 -c "import json,sys; print(len(json.load(sys.stdin)))")"
  if [ "$count" = "0" ]; then
    log "empty: $log_path (0 lines in window)"
    continue
  fi
  log "has content: $log_path ($count lines in window) - applying filter"
  safe_name="$(printf '%s' "$log_path" | tr '/' '-')"
  out_file="$OUT_DIR/eb-sweep-${safe_name}.json"
  "$SCRIPT_DIR/eb-log-query.sh" --profile "$PROFILE" --environment "$ENVIRONMENT" "${region_args[@]}" \
    --start "$START" --end "$END" --log-path "$log_path" --filter "$FILTER" --out "$out_file"
done

log "sweep complete"

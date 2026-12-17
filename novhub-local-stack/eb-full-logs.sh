#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: eb-full-logs.sh --profile PROFILE --environment NAME --out-dir DIR \\
         [--start "TIME" --end "TIME"] [--grep 'PATTERN,PATTERN2,...'] \\
         [--filter-out FILE] [--region REGION] [--wait-timeout SECS]

Triggers real work on the live EC2 instance(s): requests Elastic Beanstalk's
full log bundle (web.stdout.log, web.stderr.log, eb-engine.log, nginx/httpd
logs, and whatever else the bundle holds), waits for it, downloads it, and
extracts it safely - own directory, no path traversal, nothing from the
bundle is ever executed or made executable. Never writes to application
state. Same family as eb-log-query.sh (CloudWatch tail) - use this one when
CloudWatch doesn't have the line you need (e.g. an app writing only to
stderr, not stdout).

Idempotent: if --out-dir already holds a completed bundle (.bundle-complete
marker), the request/wait/download/extract step is skipped - it never
re-triggers log collection on the instance for a directory that already has
one. The filter step (if --start/--end/--grep given) still runs every time,
including against an already-fetched bundle.

Required:
  --profile PROFILE     AWS profile to use (see aws-profiles.conf).
  --environment NAME    EB environment name, e.g. novapp-env-cat-dev-us-west-2.
  --out-dir DIR         Directory to save the bundle under (named by you, e.g.
                         a path under perf-results/<run>/). Holds raw/,
                         extracted/, and .bundle-complete once done.

Filter options (optional):
  --start "TIME"         Best-effort: a line is kept if it has no
                         recognizable leading timestamp, or if it has one and
                         that timestamp falls in [--start, --end]. Format:
                         "YYYY-MM-DD HH:MM:SS" (UTC, same as eb-log-query.sh).
                         Recognizes ISO (app logs), nginx combined-log
                         ([16/Dec/2026:20:29:14 +0000]), nginx error.log
                         (2026/12/16 20:29:14), EB healthd (quoted epoch
                         seconds, e.g. 1797452496.181"...), and syslog/journald
                         ("Dec 16 20:29:14 host proc[pid]: ...") line formats.
                         The syslog form has no year in the log line itself,
                         so it's read as this year - wrong if a window
                         straddles a year boundary.
  --end "TIME"           See --start.
  --grep 'PAT,PAT2'      Comma-separated plain substrings, OR'd together.
                         Default: every line (no content filter).
  --filter-out FILE      Write matching lines to FILE (chmod 600) instead of
                         printing them.

Rotated logs under var/log/rotated/ and var/log/nginx/rotated/ are .gz - read
decompressed, transparently, same as any other file. A file that still isn't
valid UTF-8 text after decompression is skipped (flagged on stderr), never
printed - a corrupt or non-text file never reaches your terminal as raw
bytes. Ends with one summary line: files read, files skipped, lines in
window, and where the output went.

Other options:
  --region REGION        Overrides aws-profiles.conf's DEFAULT_REGION.
  --wait-timeout SECS    Max time to wait for a bundle generated after this
                         run's request (default: 300).
  -h, --help             Show this help and exit.

Needs AWS SSO sign-in first for PROFILE:
  aws sso login --profile PROFILE

Example (first use - the weld_stats/batch 500 window):
  ./eb-full-logs.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \\
    --out-dir /home/jasonrivero/dev/presentations/novhub-local-stack/perf-results/today/eb-full-logs \\
    --start "2026-12-16 20:28:51" --end "2026-12-16 20:29:23" \\
    --grep 'weld_stats/batch,reportHttpError,OpenSearch Error,CredentialsProviderError'
USAGE
}

PROFILE=""
ENVIRONMENT=""
REGION=""
OUT_DIR=""
START=""
END=""
GREP_PATTERNS=""
FILTER_OUT=""
WAIT_TIMEOUT=300

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --profile) PROFILE="${2:-}"; shift 2 ;;
    --environment) ENVIRONMENT="${2:-}"; shift 2 ;;
    --region) REGION="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --start) START="${2:-}"; shift 2 ;;
    --end) END="${2:-}"; shift 2 ;;
    --grep) GREP_PATTERNS="${2:-}"; shift 2 ;;
    --filter-out) FILTER_OUT="${2:-}"; shift 2 ;;
    --wait-timeout) WAIT_TIMEOUT="${2:-}"; shift 2 ;;
    *) error "unknown argument: $1"; exit 1 ;;
  esac
done

[ -n "$PROFILE" ] || { error "--profile is required"; exit 1; }
[ -n "$ENVIRONMENT" ] || { error "--environment is required"; exit 1; }
[ -n "$OUT_DIR" ] || { error "--out-dir is required"; exit 1; }

require_aws_credentials_file_0600

if [ -z "$REGION" ]; then
  AWS_PROFILES_CONF="$NOVHUB_ROOT/aws-profiles.conf"
  [ -f "$AWS_PROFILES_CONF" ] || { error "not found: $AWS_PROFILES_CONF"; exit 1; }
  REGION="$(grep -E '^DEFAULT_REGION=' "$AWS_PROFILES_CONF" | cut -d= -f2-)" || true
  [ -n "$REGION" ] || { error "DEFAULT_REGION missing from $AWS_PROFILES_CONF"; exit 1; }
fi

HELPER="$SCRIPT_DIR/python/eb_full_logs_helper.py"
MARKER="$OUT_DIR/.bundle-complete"
RAW_DIR="$OUT_DIR/raw"
EXTRACTED_DIR="$OUT_DIR/extracted"

if [ -f "$MARKER" ]; then
  log "already fetched: $OUT_DIR"
else
  mkdir -p "$RAW_DIR" "$EXTRACTED_DIR"
  chmod 700 "$RAW_DIR" "$EXTRACTED_DIR"

  log "requesting EB log bundle for $ENVIRONMENT (this runs on the live instance(s))"
  requested_at_epoch="$(date -u +%s)"
  aws elasticbeanstalk request-environment-info \
    --profile "$PROFILE" --region "$REGION" \
    --environment-name "$ENVIRONMENT" --info-type bundle >/dev/null

  log "waiting for the bundle (up to ${WAIT_TIMEOUT}s)"
  deadline=$(( $(date -u +%s) + WAIT_TIMEOUT ))
  info_json=""
  while :; do
    info_json="$(aws elasticbeanstalk retrieve-environment-info \
      --profile "$PROFILE" --region "$REGION" \
      --environment-name "$ENVIRONMENT" --info-type bundle \
      --query 'EnvironmentInfo[].{id:Ec2InstanceId,url:Message,ts:SampleTimestamp}' \
      --output json)"
    fresh_count="$(printf '%s' "$info_json" | REQUESTED_AT="$requested_at_epoch" python3 -c "
import json, os, sys
from datetime import datetime, timezone
requested_at = datetime.fromtimestamp(int(os.environ['REQUESTED_AT']), tz=timezone.utc)
data = json.load(sys.stdin)
fresh = [e for e in data if datetime.fromisoformat(e['ts'].replace('Z', '+00:00')) >= requested_at]
print(len(fresh))
")"
    if [ -n "$fresh_count" ] && [ "$fresh_count" != "0" ]; then
      break
    fi
    if [ "$(date -u +%s)" -ge "$deadline" ]; then
      error "timed out after ${WAIT_TIMEOUT}s waiting for a fresh bundle - the instance(s) may be unhealthy, or retry with a longer --wait-timeout"
      exit 1
    fi
    sleep 10
  done

  # retrieve-environment-info can list more than one bundle entry per instance (earlier
  # requests this environment accumulated) - keep only the freshest (max SampleTimestamp)
  # entry per instance, so a stale entry never wins over the one just requested above.
  info_json="$(printf '%s' "$info_json" | python3 -c "
import json, sys
from datetime import datetime
data = json.load(sys.stdin)
best = {}
for e in data:
    ts = datetime.fromisoformat(e['ts'].replace('Z', '+00:00'))
    if e['id'] not in best or ts > best[e['id']][0]:
        best[e['id']] = (ts, e)
print(json.dumps([e for _, e in best.values()]))
")"

  instance_count="$(printf '%s' "$info_json" | python3 -c "import json,sys; print(len(json.load(sys.stdin)))")"
  log "bundle ready for $instance_count instance(s); downloading"

  printf '%s' "$info_json" | python3 -c "
import json, sys
for e in json.load(sys.stdin):
    print(e['id'] + '\t' + e['url'])
" | while IFS=$'\t' read -r instance_id url; do
    raw_path="$RAW_DIR/${instance_id}.bin"
    printf 'url = \"%s\"\n' "$url" | curl --fail --silent --show-error --config - -o "$raw_path"
    chmod 600 "$raw_path"
    python3 "$HELPER" extract "$raw_path" "$EXTRACTED_DIR/$instance_id"
  done

  printf '%s' "$info_json" | python3 -c "
import json, sys
for e in json.load(sys.stdin):
    print(e['id'] + ' ' + e['ts'])
" > "$MARKER"
  chmod 600 "$MARKER"
  log "created: $MARKER"
fi

if [ -n "$GREP_PATTERNS" ] || [ -n "$START" ] || [ -n "$END" ]; then
  filter_args=(python3 "$HELPER" filter "$EXTRACTED_DIR" --grep "$GREP_PATTERNS")
  [ -n "$START" ] && filter_args+=(--start "$START")
  [ -n "$END" ] && filter_args+=(--end "$END")
  [ -n "$FILTER_OUT" ] && filter_args+=(--out "$FILTER_OUT")
  "${filter_args[@]}"
fi

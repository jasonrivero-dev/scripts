#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: eb-secret-fetch-count.sh --profile PROFILE --environment NAME \\
         --out-dir DIR --start "TIME" --end "TIME"
         [--attempt-pattern 'TEXT'] [--failure-pattern 'TEXT']
         [--region REGION] [--wait-timeout SECS]

Read-only: counts Secrets Manager fetch attempts and failures separately in a
capture window, for before/after comparison around the HUB-168 caching fix.
Wraps eb-full-logs.sh - never calls AWS directly itself, and inherits its
idempotent bundle fetch (a directory that already has a completed bundle is
not re-fetched; only the count step re-runs).

NovApi logs two distinct lines (confirmed from code, HUB-168 PROC-3/PROC-4):
  - every attempt (success or failure), utils/secrets.js:16, stdout:
      Fetching secret '<name>' from Secrets Manager
  - failures only, existing line, stderr:
      Error fetching secret '<name>' from Secrets Manager: ...
Both name the secret (e.g. 'OPENSEARCH', 'JWT'), never the value - safe to
relay as-is, but this script only ever writes/prints a count, never the
secret name either.

The attempt line is not yet deployed as of this writing (HUB-168 PROC-4) -
until it is, attempts will count 0 regardless of real call volume; that is
expected, not a bug in this script.

Required:
  --profile PROFILE     AWS profile to use (see aws-profiles.conf).
  --environment NAME    EB environment name, e.g. novapp-env-cat-dev-us-west-2.
  --out-dir DIR         Passed through to eb-full-logs.sh (bundle cache dir).
                         Also holds secret-fetch-lines.txt (the matched raw
                         lines) and secret-fetch-count.txt (the two counts)
                         once this run completes.
  --start "TIME"        UTC start, e.g. "2026-12-16 20:28:00".
  --end "TIME"          UTC end, same format.

Other options:
  --attempt-pattern 'TEXT'   Case-sensitive substring counted as an attempt.
                             Default: "Fetching secret '" (capital F).
  --failure-pattern 'TEXT'   Case-sensitive substring counted as a failure.
                             Default: "Error fetching secret '" (lowercase f).
  --region REGION            Overrides aws-profiles.conf's DEFAULT_REGION.
  --wait-timeout SECS        Passed through to eb-full-logs.sh (default: 300).
  -h, --help                 Show this help and exit.

Needs AWS SSO sign-in first for PROFILE:
  aws sso login --profile PROFILE

Example (run once before the NovApi caching fix deploys, once after, same
window length, then diff the two count files):
  ./eb-secret-fetch-count.sh --profile novai-dev \\
    --environment novapp-env-cat-dev-us-west-2 \\
    --out-dir /path/to/your/run/dir/before \\
    --start "2026-12-17 10:00:00" --end "2026-12-17 10:05:00"
USAGE
}

PROFILE=""
ENVIRONMENT=""
REGION=""
OUT_DIR=""
START=""
END=""
ATTEMPT_PATTERN="Fetching secret '"
FAILURE_PATTERN="Error fetching secret '"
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
    --attempt-pattern) ATTEMPT_PATTERN="${2:-}"; shift 2 ;;
    --failure-pattern) FAILURE_PATTERN="${2:-}"; shift 2 ;;
    --wait-timeout) WAIT_TIMEOUT="${2:-}"; shift 2 ;;
    *) error "unknown argument: $1"; exit 1 ;;
  esac
done

[ -n "$PROFILE" ] || { error "--profile is required"; exit 1; }
[ -n "$ENVIRONMENT" ] || { error "--environment is required"; exit 1; }
[ -n "$OUT_DIR" ] || { error "--out-dir is required"; exit 1; }
[ -n "$START" ] || { error "--start is required"; exit 1; }
[ -n "$END" ] || { error "--end is required"; exit 1; }
[ -n "$ATTEMPT_PATTERN" ] || { error "--attempt-pattern cannot be empty"; exit 1; }
[ -n "$FAILURE_PATTERN" ] || { error "--failure-pattern cannot be empty"; exit 1; }

region_args=()
[ -n "$REGION" ] && region_args=(--region "$REGION")

LINES_FILE="$OUT_DIR/secret-fetch-lines.txt"
COUNT_FILE="$OUT_DIR/secret-fetch-count.txt"

"$SCRIPT_DIR/eb-full-logs.sh" --profile "$PROFILE" --environment "$ENVIRONMENT" \
  "${region_args[@]}" --out-dir "$OUT_DIR" --start "$START" --end "$END" \
  --grep "$ATTEMPT_PATTERN,$FAILURE_PATTERN" --filter-out "$LINES_FILE" \
  --wait-timeout "$WAIT_TIMEOUT"

ATTEMPT_COUNT="$(grep -cF -- "$ATTEMPT_PATTERN" "$LINES_FILE" || true)"
FAILURE_COUNT="$(grep -cF -- "$FAILURE_PATTERN" "$LINES_FILE" || true)"

{
  printf '%s attempt(s) matching "%s" in [%s, %s]\n' "$ATTEMPT_COUNT" "$ATTEMPT_PATTERN" "$START" "$END"
  printf '%s failure(s) matching "%s" in [%s, %s]\n' "$FAILURE_COUNT" "$FAILURE_PATTERN" "$START" "$END"
} > "$COUNT_FILE"
chmod 600 "$COUNT_FILE"
log "created: $COUNT_FILE (attempts=$ATTEMPT_COUNT, failures=$FAILURE_COUNT)"

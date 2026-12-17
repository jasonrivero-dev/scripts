#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: check-secret-binary.sh --profile PROFILE [--region REGION] \\
         [--names NAME1,NAME2,...] [--out FILE]

Read-only (HUB-168 API-17, PR 128 Kelvin comment): for each secret name
NovApi reads, prints "string=<bool> binary=<bool>" - whether Secrets Manager
holds it as SecretString or SecretBinary. Booleans only - never prints a
secret value. Calls secretsmanager:GetSecretValue directly (AWS CLI's
--query projects the response down to two booleans before anything reaches
this script's own stdout; --output json plus a key-based read, not
positional text, so a line can't be misread by value order) - UNCONFIRMED
whether PROFILE's SSO role has that permission; a denial is reported
per-name as "not readable", not a script failure.

Required:
  --profile PROFILE     AWS profile to use (see aws-profiles.conf).

Other options:
  --region REGION        Overrides aws-profiles.conf's DEFAULT_REGION.
  --names NAME1,NAME2    Comma-separated secret names to check (default:
                         OPENSEARCH,DB,JWT,NOVAPI_ADMIN,FACTORY_BOOTSTRAP,
                         LICENSING,SENDGRID,WRIKE - the names NovApi reads).
  --out FILE             Write results to FILE (chmod 600) instead of stdout.
  -h, --help             Show this help and exit.

Needs AWS SSO sign-in first for PROFILE:
  aws sso login --profile PROFILE

Example:
  ./check-secret-binary.sh --profile novai-dev
USAGE
}

PROFILE=""
REGION=""
NAMES_CSV="OPENSEARCH,DB,JWT,NOVAPI_ADMIN,FACTORY_BOOTSTRAP,LICENSING,SENDGRID,WRIKE"
OUT=""

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --profile) PROFILE="${2:-}"; shift 2 ;;
    --region) REGION="${2:-}"; shift 2 ;;
    --names) NAMES_CSV="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    *) error "unknown argument: $1"; exit 1 ;;
  esac
done

[ -n "$PROFILE" ] || { error "--profile is required"; exit 1; }
[ -n "$NAMES_CSV" ] || { error "--names cannot be empty"; exit 1; }

require_aws_credentials_file_0600

if [ -z "$REGION" ]; then
  AWS_PROFILES_CONF="$NOVHUB_ROOT/aws-profiles.conf"
  [ -f "$AWS_PROFILES_CONF" ] || { error "not found: $AWS_PROFILES_CONF"; exit 1; }
  REGION="$(grep -E '^DEFAULT_REGION=' "$AWS_PROFILES_CONF" | cut -d= -f2-)" || true
  [ -n "$REGION" ] || { error "DEFAULT_REGION missing from $AWS_PROFILES_CONF"; exit 1; }
fi

IFS=',' read -r -a NAMES <<< "$NAMES_CSV"

LINES=()
for name in "${NAMES[@]}"; do
  result="$(aws secretsmanager get-secret-value --secret-id "$name" \
    --profile "$PROFILE" --region "$REGION" \
    --query '{string: SecretString != `null`, binary: SecretBinary != `null`}' \
    --output json 2>&1)" \
    && LINES+=("$name  $(printf '%s' "$result" | python3 -c '
import json, sys
r = json.load(sys.stdin)
print("string=" + str(r["string"]) + " binary=" + str(r["binary"]))
')") \
    || LINES+=("$name  not readable: ${result%%$'\n'*}")
done

if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  printf '%s\n' "${LINES[@]}" > "$OUT"
  chmod 600 "$OUT"
  log "wrote: $OUT"
else
  printf '%s\n' "${LINES[@]}"
fi

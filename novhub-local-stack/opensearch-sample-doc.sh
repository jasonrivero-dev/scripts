#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: opensearch-sample-doc.sh --env ENV --exists-fields "f1,f2,..." --print-fields "f1,f2,..." [options]

Read-only: runs one OpenSearch _search against the index configured in
.state/secrets/novai-<env>/OPENSEARCH.secrets, through cloud-tunnel.sh's forward - the same
tunnel/secrets wiring cloud-ingest.sh uses. Filters to documents where every --exists-fields
field is present, and prints --print-fields from each matching document's _source. Never
writes to OpenSearch.

Required:
  --env ENV                 dev/test/... - picks .state/secrets/novai-<env>/OPENSEARCH.secrets
  --exists-fields "f1,f2"    only return documents where ALL of these fields exist
  --print-fields "f1,f2"     only print these fields from each matching document's _source

Options:
  --size N                   up to N matching documents (default: 1)
  --index NAME                overrides the index name from OPENSEARCH.secrets
  --out FILE                  write JSON output to FILE (chmod 600) instead of stdout
  -h, --help                  show this help and exit

Needs, same as cloud-ingest.sh:
  ./cloud-tunnel.sh open --env <env>
  ./cloud-hosts.sh add --env <env>
  a live AWS SSO session for <env>'s profile in cloud-env.env (DEV_AWS_PROFILE, ...)

Example - check whether @timestamp and arc_on_utc ever diverge on a weld_summary document:
  ./opensearch-sample-doc.sh --env dev \\
    --exists-fields "@timestamp,arc_on_utc,weld_summary" \\
    --print-fields "@timestamp,arc_on_utc"
USAGE
}

ENV_NAME=""
EXISTS_FIELDS=""
PRINT_FIELDS=""
SIZE="1"
INDEX_OVERRIDE=""
OUT=""

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --env) ENV_NAME="$2"; shift 2 ;;
    --exists-fields) EXISTS_FIELDS="$2"; shift 2 ;;
    --print-fields) PRINT_FIELDS="$2"; shift 2 ;;
    --size) SIZE="$2"; shift 2 ;;
    --index) INDEX_OVERRIDE="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    *) error "unknown argument: $1"; exit 1 ;;
  esac
done

[ -n "$ENV_NAME" ] || { error "--env is required"; exit 1; }
[ -n "$EXISTS_FIELDS" ] || { error "--exists-fields is required"; exit 1; }
[ -n "$PRINT_FIELDS" ] || { error "--print-fields is required"; exit 1; }
[[ "$SIZE" =~ ^[0-9]+$ ]] && [ "$SIZE" -ge 1 ] || { error "--size must be a positive integer"; exit 1; }

ENV_UPPER="$(echo "$ENV_NAME" | tr '[:lower:]' '[:upper:]')"

ensure_cloud_env_config
AWS_REGION_CFG="$(cloud_env_get "${ENV_UPPER}_AWS_REGION")"
AWS_PROFILE_CFG="$(cloud_env_get "${ENV_UPPER}_AWS_PROFILE")"
[ -n "$AWS_REGION_CFG" ] || { error "no AWS region configured for '$ENV_NAME' in $CLOUD_ENV_CONFIG_FILE"; exit 1; }
[ -n "$AWS_PROFILE_CFG" ] || { error "no AWS profile configured for '$ENV_NAME' in $CLOUD_ENV_CONFIG_FILE"; exit 1; }
require_aws_credentials_file_0600

is_running "cloud-tunnel-${ENV_NAME}-es" || { error "OpenSearch forward for '$ENV_NAME' is not open - run: ./cloud-tunnel.sh open --env $ENV_NAME"; exit 1; }

SECRETS_DIR="$NOVHUB_ROOT/.state/secrets/novai-${ENV_NAME}"
ES_FILE="$SECRETS_DIR/OPENSEARCH.secrets"
[ -f "$ES_FILE" ] || { error "missing: $ES_FILE"; exit 1; }
ES_HOST_RAW="$(secrets_kv_get "$ES_FILE" host)"
[ -n "$ES_HOST_RAW" ] || { error "no 'host' key found in $ES_FILE"; exit 1; }
ES_HOST="$(normalize_host "$ES_HOST_RAW")"
[ -n "$ES_HOST" ] || { error "$ES_FILE: 'host' value doesn't look like a plain hostname after stripping scheme/path/port"; exit 1; }
INDEX="${INDEX_OVERRIDE:-$(secrets_kv_get "$ES_FILE" index)}"
[ -n "$INDEX" ] || { error "no 'index' key found in $ES_FILE and no --index override given"; exit 1; }

ensure_cloud_tunnel_ports
ES_LOOPBACK="$(cloud_tunnel_port_get "${ENV_UPPER}_OPENSEARCH_LOOPBACK")"
[ -n "$ES_LOOPBACK" ] || { error "no OpenSearch loopback address configured for '$ENV_NAME' in $CLOUD_TUNNEL_PORTS_FILE"; exit 1; }

EXPECTED_HOSTS_LINE="${ES_LOOPBACK} ${ES_HOST} $(cloud_hosts_marker "$ENV_NAME")"
grep -qF "$EXPECTED_HOSTS_LINE" /etc/hosts || { error "/etc/hosts line for '$ENV_NAME' is missing or stale - run: ./cloud-hosts.sh add --env $ENV_NAME"; exit 1; }

VENV_DIR="$NOVHUB_ROOT/.venv"
if [ -d "$VENV_DIR" ]; then
  log "already exists: $VENV_DIR"
else
  python3 -m venv "$VENV_DIR"
  log "created: $VENV_DIR"
fi
"$VENV_DIR/bin/pip" install -q -r "$NOVHUB_ROOT/requirements.txt"

export OPENSEARCH_SAMPLE_ES_LOOPBACK="$ES_LOOPBACK"
export OPENSEARCH_SAMPLE_AWS_REGION="$AWS_REGION_CFG"
export OPENSEARCH_SAMPLE_AWS_PROFILE="$AWS_PROFILE_CFG"
export OPENSEARCH_SAMPLE_ES_HOST="$ES_HOST"
export OPENSEARCH_SAMPLE_INDEX="$INDEX"
export OPENSEARCH_SAMPLE_EXISTS_FIELDS="$EXISTS_FIELDS"
export OPENSEARCH_SAMPLE_PRINT_FIELDS="$PRINT_FIELDS"
export OPENSEARCH_SAMPLE_SIZE="$SIZE"

if [ -n "$OUT" ]; then
  "$VENV_DIR/bin/python" "$NOVHUB_ROOT/opensearch-sample-doc.py" > "$OUT"
  chmod 600 "$OUT"
  log "wrote: $OUT"
else
  exec "$VENV_DIR/bin/python" "$NOVHUB_ROOT/opensearch-sample-doc.py"
fi

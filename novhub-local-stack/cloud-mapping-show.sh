#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-mapping-show.sh --env dev|test [--field NAME]

HUB-106: read-only. For each backing index of the secrets file's OpenSearch
index, prints the type of run_id and the names and types of the fields under
one object field (default weld_session). Uses SigV4 through the env's open
cloud-tunnel.sh tunnel. Run it for dev and test to compare the pre-ingest
audit's required field weld_session.job_id.

  --env dev|test   which environment to read
  --field NAME     object field to list (default weld_session)
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ENV_NAME=""
FIELD_NAME="weld_session"
while [ $# -gt 0 ]; do
  case "$1" in
    --env) ENV_NAME="$2"; shift 2 ;;
    --field) FIELD_NAME="$2"; shift 2 ;;
    *) error "Unknown argument: $1"; exit 1 ;;
  esac
done
case "$ENV_NAME" in
  dev) ENV_PREFIX=DEV ;;
  test) ENV_PREFIX=TEST ;;
  *) error "--env dev|test is required"; exit 1 ;;
esac

is_running "cloud-tunnel-${ENV_NAME}-es" || { error "tunnel for '$ENV_NAME' is not open - run: ./cloud-tunnel.sh open --env $ENV_NAME"; exit 1; }
ensure_cloud_tunnel_ports >/dev/null
ensure_cloud_env_config >/dev/null
SECRETS_DIR="$NOVHUB_ROOT/.state/secrets/novai-${ENV_NAME}"
[ -d "$SECRETS_DIR" ] || { error "missing: $SECRETS_DIR"; exit 1; }
AWS_REGION_CFG="$(cloud_env_get "${ENV_PREFIX}_AWS_REGION")"
AWS_PROFILE_CFG="$(cloud_env_get "${ENV_PREFIX}_AWS_PROFILE")"
[ -n "$AWS_REGION_CFG" ] && [ -n "$AWS_PROFILE_CFG" ] || { error "${ENV_PREFIX}_AWS_REGION and ${ENV_PREFIX}_AWS_PROFILE are required in $CLOUD_ENV_CONFIG_FILE"; exit 1; }

export CLOUD_MAP_ENV="$ENV_NAME"
export CLOUD_MAP_ES_LOOPBACK="$(cloud_tunnel_port_get "${ENV_PREFIX}_OPENSEARCH_LOOPBACK")"
export CLOUD_MAP_SECRETS_DIR="$SECRETS_DIR"
export CLOUD_MAP_AWS_REGION="$AWS_REGION_CFG"
export CLOUD_MAP_AWS_PROFILE="$AWS_PROFILE_CFG"
export CLOUD_MAP_FIELD="$FIELD_NAME"
exec "$NOVHUB_ROOT/.venv/bin/python" "$NOVHUB_ROOT/cloud-mapping-show.py"

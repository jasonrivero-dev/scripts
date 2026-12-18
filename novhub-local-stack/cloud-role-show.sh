#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-role-show.sh --env dev|test [--role NAME]

HUB-106: read-only. Prints the cluster and index permissions of one OpenSearch
security role (default opensearch-API-role), read with the basic-auth login
from .state/secrets/novai-<env>/OPENSEARCH.secrets through the env's open
cloud-tunnel.sh tunnel. Prints action names only, never a secret or an ARN.
Run it for dev and for test to compare what each role allows.

  --env dev|test   which environment to read
  --role NAME      security role name (default opensearch-API-role)
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ENV_NAME=""
ROLE_NAME="opensearch-API-role"
while [ $# -gt 0 ]; do
  case "$1" in
    --env) ENV_NAME="$2"; shift 2 ;;
    --role) ROLE_NAME="$2"; shift 2 ;;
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
SECRETS_DIR="$NOVHUB_ROOT/.state/secrets/novai-${ENV_NAME}"
[ -d "$SECRETS_DIR" ] || { error "missing: $SECRETS_DIR"; exit 1; }

export CLOUD_ROLE_ENV="$ENV_NAME"
export CLOUD_ROLE_ES_LOOPBACK="$(cloud_tunnel_port_get "${ENV_PREFIX}_OPENSEARCH_LOOPBACK")"
export CLOUD_ROLE_SECRETS_DIR="$SECRETS_DIR"
export CLOUD_ROLE_NAME="$ROLE_NAME"
exec "$NOVHUB_ROOT/.venv/bin/python" "$NOVHUB_ROOT/cloud-role-show.py"

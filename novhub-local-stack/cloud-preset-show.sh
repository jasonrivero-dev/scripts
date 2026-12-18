#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-preset-show.sh --env dev|test [--robot-id N]

HUB-106: read-only. With --robot-id, prints every column of that robot's
weld_monitoring_presets rows. Without it, lists every robot with a live preset
how many of its presets carry the settings of dev's working ingest row
(gas, wire, joint, position, thickness), and its weld_presets_associations row count. Through the env's open cloud-tunnel.sh DB forward with the login of
.state/secrets/novai-<env>/DB.secrets (never printed). opensearch-ingester
writes weld_presets_associations only for a robot that has such a row.

  --env dev|test   which environment to read
  --robot-id N     robot whose preset rows are shown (omit to list all robots)
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ENV_NAME=""
ROBOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --env) ENV_NAME="$2"; shift 2 ;;
    --robot-id) ROBOT="$2"; shift 2 ;;
    *) error "Unknown argument: $1"; exit 1 ;;
  esac
done
case "$ENV_NAME" in
  dev) ENV_PREFIX=DEV ;;
  test) ENV_PREFIX=TEST ;;
  *) error "--env dev|test is required"; exit 1 ;;
esac
[ -z "$ROBOT" ] || [[ "$ROBOT" =~ ^[0-9]+$ ]] || { error "--robot-id must be a number"; exit 1; }

is_running "cloud-tunnel-${ENV_NAME}-db" || { error "tunnel for '$ENV_NAME' is not open - run: ./cloud-tunnel.sh open --env $ENV_NAME"; exit 1; }
ensure_cloud_tunnel_ports >/dev/null
SECRETS_DIR="$NOVHUB_ROOT/.state/secrets/novai-${ENV_NAME}"
[ -d "$SECRETS_DIR" ] || { error "missing: $SECRETS_DIR"; exit 1; }

export CLOUD_PRESET_ENV="$ENV_NAME"
export CLOUD_PRESET_DB_LOCAL_PORT="$(cloud_tunnel_port_get "${ENV_PREFIX}_DB_LOCAL_PORT")"
export CLOUD_PRESET_SECRETS_DIR="$SECRETS_DIR"
export CLOUD_PRESET_ROBOT_ID="$ROBOT"
exec "$NOVHUB_ROOT/.venv/bin/python" "$NOVHUB_ROOT/cloud-preset-show.py"

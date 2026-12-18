#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-preset-seed.sh --env dev|test --robot-id N [--remove] [--apply]

HUB-106: opensearch-ingester writes weld_presets_associations only for a robot
with a live weld_monitoring_presets row whose settings match the ingest's. This
adds that one row (procedure 'perf-ingest', user_id NULL, settings copied from
dev's working row for robot 1555) through the env's open cloud-tunnel.sh DB
forward. Without --apply it only reports.
  seed (default)  prints 'already present' when a live matching preset exists,
                  'would insert ...' without --apply, 'created: ...' with it;
                  stops with an error when user_id cannot be NULL
  --remove        deletes only this tool's 'perf-ingest' preset of the robot
                  ('already removed' when none); remove the ingest's synthetic
                  runs first, because their association rows point at it

  --env dev|test   which environment's database
  --robot-id N     robot that gets (or loses) the preset
  --apply          make the change; without it nothing is written
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ENV_NAME=""
ROBOT=""
ACTION="seed"
APPLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --env) ENV_NAME="$2"; shift 2 ;;
    --robot-id) ROBOT="$2"; shift 2 ;;
    --remove) ACTION="remove"; shift ;;
    --apply) APPLY=1; shift ;;
    *) error "Unknown argument: $1"; exit 1 ;;
  esac
done
case "$ENV_NAME" in
  dev) ENV_PREFIX=DEV ;;
  test) ENV_PREFIX=TEST ;;
  *) error "--env dev|test is required"; exit 1 ;;
esac
[[ "$ROBOT" =~ ^[0-9]+$ ]] || { error "--robot-id N is required (a number)"; exit 1; }

is_running "cloud-tunnel-${ENV_NAME}-db" || { error "tunnel for '$ENV_NAME' is not open - run: ./cloud-tunnel.sh open --env $ENV_NAME"; exit 1; }
ensure_cloud_tunnel_ports >/dev/null
SECRETS_DIR="$NOVHUB_ROOT/.state/secrets/novai-${ENV_NAME}"
[ -d "$SECRETS_DIR" ] || { error "missing: $SECRETS_DIR"; exit 1; }

export CLOUD_SEED_ENV="$ENV_NAME"
export CLOUD_SEED_DB_LOCAL_PORT="$(cloud_tunnel_port_get "${ENV_PREFIX}_DB_LOCAL_PORT")"
export CLOUD_SEED_SECRETS_DIR="$SECRETS_DIR"
export CLOUD_SEED_ROBOT_ID="$ROBOT"
export CLOUD_SEED_ACTION="$ACTION"
export CLOUD_SEED_APPLY="$APPLY"
exec "$NOVHUB_ROOT/.venv/bin/python" "$NOVHUB_ROOT/cloud-preset-seed.py"

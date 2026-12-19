#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-preset-seed.sh --env dev|test --robot-id N [--remove] [--apply]

HUB-106: opensearch-ingester writes weld_presets_associations only for a robot
with a live weld_monitoring_presets row whose settings match the ingest's. This
adds one row per known combo (perf-ingest, perf-ingest-2, perf-ingest-3 -
INGEST_PRESET_COMBOS in cloud_common.py, user_id NULL) through the env's open
cloud-tunnel.sh DB forward, so perfload can cycle a run's weld_summary codes
through more than one real gas/wire/joint/thickness/position combination.
Without --apply it only reports. Each combo is handled independently and
idempotently - already seeding 2 of 3 and re-running only adds the missing one.
  seed (default)  per combo: prints 'already present' when a live matching
                  preset exists, 'would insert ...' without --apply,
                  'created ...' with it; stops that one combo with an error
                  when user_id cannot be NULL
  --remove        deletes only this tool's own presets (perf-ingest*) of the
                  robot, one combo at a time ('already removed' per combo with
                  none); remove the ingest's synthetic runs first, because
                  their association rows point at these presets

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

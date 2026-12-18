#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: cloud-role-map.sh --env dev|test [--role NAME] [--apply]

HUB-106: gives the AWS identity your cloud-env.env profile signs in with an
OpenSearch security role (default all_access, what dev uses for the SSO admin
login). Through the env's open cloud-tunnel.sh tunnel:
  1. reads the identity's backend roles as the domain sees them (SigV4),
  2. reads the role's current mapping with the basic-auth admin login,
  3. without --apply only reports 'already mapped' or 'would add N';
     with --apply saves the old mapping to .state (mode 0600), adds the
     identity's backend roles, and verifies the identity now holds the role.
Existing users, hosts and backend roles of the mapping are kept. Prints counts and
role names only, never a backend role value.

  --env dev|test   which environment's domain to change
  --role NAME      security role to map into (default all_access)
  --apply          make the change; without it nothing is written
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ENV_NAME=""
ROLE_NAME="all_access"
APPLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --env) ENV_NAME="$2"; shift 2 ;;
    --role) ROLE_NAME="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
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

export CLOUD_ROLE_ENV="$ENV_NAME"
export CLOUD_ROLE_ES_LOOPBACK="$(cloud_tunnel_port_get "${ENV_PREFIX}_OPENSEARCH_LOOPBACK")"
export CLOUD_ROLE_SECRETS_DIR="$SECRETS_DIR"
export CLOUD_ROLE_NAME="$ROLE_NAME"
export CLOUD_ROLE_AWS_REGION="$AWS_REGION_CFG"
export CLOUD_ROLE_AWS_PROFILE="$AWS_PROFILE_CFG"
export CLOUD_ROLE_STATE_DIR="$STATE_DIR"
export CLOUD_ROLE_APPLY="$APPLY"
exec "$NOVHUB_ROOT/.venv/bin/python" "$NOVHUB_ROOT/cloud-role-map.py"

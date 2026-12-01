#!/usr/bin/env bash
set -euo pipefail

EXPECTED_DB_PORT=5433
EXPECTED_DB_NAME=swrdb_aggr
LOCAL_TARGET=local

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: novapi-migrate.sh

Applies NovApi's pending DB migrations on the local stack by calling
PUT <NOVAPI_URL>/api/v1/admin/init with an admin user's JWT (Bearer). The route
applies ALL unrecorded files in NovApi's db/migrations in one call.

  nothing pending   prints "already applied" and exits 0
  otherwise         prints "applied: <file>" for each file, then a count

Refuses unless all hold: NOVAPI_URL is localhost; the stack's own NovApi is
running (run-novhub.sh start novapi); cloud-local NovApi is not running; the
container cloud_db_dev is running; NovApi's .env says DB_PORT=$EXPECTED_DB_PORT
and DB_NAME=$EXPECTED_DB_NAME. It never touches swrdb on port 5432.

Login: NOVAPI_URL from perf-targets.env, credentials from
.state/secrets/perf-test-user.secret (one line, email:password, mode 0600) -
the local seeded admin user. The token and password are never printed or put
on a command line.
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/steps/novapi.sh"
source "$SCRIPT_DIR/steps/cloud_local.sh"

ensure_perf_config "$LOCAL_TARGET"
NOVAPI_URL="$(perf_config_get NOVAPI_URL)"
case "$NOVAPI_URL" in
  http://localhost:*|http://127.0.0.1:*) ;;
  *) error "NOVAPI_URL '$NOVAPI_URL' is not localhost - refusing"; exit 1 ;;
esac
export NOVAPI_URL

if is_running "$CLOUD_LOCAL_API_PROCESS"; then
  error "cloud-local NovApi is running (it uses the dev cloud database) - stop it with ./cloud-local.sh stop --env dev first - refusing"
  exit 1
fi
if ! is_running novapi; then
  error "the stack's NovApi is not running - start it with ./run-novhub.sh start novapi - refusing"
  exit 1
fi
if ! container_running "$NOVAPI_DB_CONTAINER"; then
  error "$NOVAPI_DB_CONTAINER is not running - refusing"
  exit 1
fi

env_value() {
  grep -E "^$1=" "$NOVAPI_REPO/.env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d "\"' "
}
if [ "$(env_value DB_PORT)" != "$EXPECTED_DB_PORT" ] || [ "$(env_value DB_NAME)" != "$EXPECTED_DB_NAME" ]; then
  error "$NOVAPI_REPO/.env must have DB_PORT=$EXPECTED_DB_PORT and DB_NAME=$EXPECTED_DB_NAME - refusing"
  exit 1
fi
log "ok: NovApi runs against $EXPECTED_DB_NAME on port $EXPECTED_DB_PORT ($NOVAPI_DB_CONTAINER)"

PERF_SECRET_FILE="$(perf_secret_file_for_target "$LOCAL_TARGET")"
export PERF_SECRET_FILE
if [ ! -f "$PERF_SECRET_FILE" ]; then
  error "login secret not found: $PERF_SECRET_FILE (one line, email:password, mode 0600) - refusing"
  exit 1
fi
secret_mode="$(stat -c '%a' "$PERF_SECRET_FILE")"
if [ "$secret_mode" != "600" ]; then
  error "$PERF_SECRET_FILE is mode $secret_mode, not 0600 - refusing"
  exit 1
fi

VENV_DIR="$NOVHUB_ROOT/.venv"
if [ -d "$VENV_DIR" ]; then
  log "already exists: $VENV_DIR"
else
  python3 -m venv "$VENV_DIR"
  log "created: $VENV_DIR"
fi
"$VENV_DIR/bin/pip" install -q -r "$NOVHUB_ROOT/requirements.txt"

exec "$VENV_DIR/bin/python" "$NOVHUB_ROOT/novapi-migrate.py"

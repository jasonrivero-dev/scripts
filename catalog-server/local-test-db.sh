#!/usr/bin/env bash
# Creates or drops the test database of the integration tests on this machine, owned by the catalog role; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--drop]
       $(basename "$0") -h | --help

Creates the database DB_TEST_NAME of database.conf (owner DB_ROLE, connections from PUBLIC revoked) and gives the read-only role
API_ROLE of api.conf CONNECT on it and nothing else. The roles come from the installer: run ./local-install.sh first. psql runs as the
postgres OS user through sudo with the SQL on standard input. Each step prints "already ..." or "created". Exit 0 when the database
and the grant are in place, 1 otherwise.
  --drop   remove DB_TEST_NAME and nothing else, closing open connections to it; prints "already absent" or "removed"
USAGE
}

PROTECTED_DATABASES="catalog swrdb_aggr postgres template0 template1"

pg_admin() { # psql as the postgres OS user
  if [ "$(id -u)" -eq 0 ]; then (cd / && runuser -u postgres -- psql -X -q -tA -v ON_ERROR_STOP=1 "$@")
  else (cd / && sudo -u postgres psql -X -q -tA -v ON_ERROR_STOP=1 "$@"); fi
}
pg_value() { pg_admin -d postgres -c "$1"; }

ensure_database() {
  if [ "$(pg_value "SELECT 1 FROM pg_database WHERE datname='$DB_TEST_NAME'")" = 1 ]; then log "database $DB_TEST_NAME: already exists"; return 0; fi
  printf 'CREATE DATABASE %s OWNER %s;\nREVOKE CONNECT ON DATABASE %s FROM PUBLIC;\n' "$DB_TEST_NAME" "$DB_ROLE" "$DB_TEST_NAME" | pg_admin -d postgres >/dev/null \
    || { error "database $DB_TEST_NAME: create failed"; return 1; }
  log "database $DB_TEST_NAME: created"
}

ensure_connect() {
  if [ "$(pg_value "SELECT has_database_privilege('$API_ROLE', '$DB_TEST_NAME', 'CONNECT')")" = t ]; then log "database $DB_TEST_NAME: $API_ROLE already has CONNECT"; return 0; fi
  printf 'GRANT CONNECT ON DATABASE %s TO %s;\n' "$DB_TEST_NAME" "$API_ROLE" | pg_admin -d postgres >/dev/null \
    || { error "database $DB_TEST_NAME: CONNECT grant failed"; return 1; }
  [ "$(pg_value "SELECT has_database_privilege('$API_ROLE', '$DB_TEST_NAME', 'CONNECT')")" = t ] || { error "database $DB_TEST_NAME: CONNECT not in effect after the grant"; return 1; }
  log "database $DB_TEST_NAME: $API_ROLE created CONNECT"
}

drop_database() {
  local found
  case " $PROTECTED_DATABASES " in *" $DB_TEST_NAME "*) error "refusing: DB_TEST_NAME '$DB_TEST_NAME' is a protected database"; return 1 ;; esac
  found="$(pg_value "SELECT 1 FROM pg_database WHERE datname='$DB_TEST_NAME'")" || { error "database $DB_TEST_NAME: PostgreSQL does not answer"; return 1; }
  if [ "$found" != 1 ]; then log "database $DB_TEST_NAME: already absent"; return 0; fi
  printf 'DROP DATABASE %s WITH (FORCE);\n' "$DB_TEST_NAME" | pg_admin -d postgres >/dev/null || { error "database $DB_TEST_NAME: drop failed"; return 1; }
  log "database $DB_TEST_NAME: removed"
}

main() {
  local r drop=0
  case "${1:-}" in -h|--help) usage; exit 0 ;; --drop) drop=1 ;; "") ;; *) error "unknown option: $1"; exit 2 ;; esac
  load_conf
  [ -n "$DB_TEST_NAME" ] || { log "no test database configured (DB_TEST_NAME is empty)"; exit 0; }
  if [ "$drop" -eq 1 ]; then drop_database; exit $?; fi
  [ -n "$API_ROLE" ] || { error "API_ROLE is missing from api.conf"; exit 1; }
  for r in "$DB_ROLE" "$API_ROLE"; do
    [ "$(pg_value "SELECT 1 FROM pg_roles WHERE rolname='$r'")" = 1 ] || { error "role $r does not exist: run ./local-install.sh first"; exit 1; }
  done
  ensure_database && ensure_connect
}

main "$@"

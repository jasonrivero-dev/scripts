#!/usr/bin/env bash
# Creates the read-only PostgreSQL role of the catalog read API (SELECT on nine tables and views) and proves it cannot write; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"
source "$SCRIPT_DIR/api-lib.sh"

SCRAM_PY="$SCRIPT_DIR/scram-verifier.py"
CHECK_ONLY=0; RESET=0; PASSWORD=""; FAILED=0; PGPASS=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check] [--reset-password]
       $(basename "$0") -h | --help

Creates the role API_ROLE from $(basename "$API_CONF") on the host cluster: login only, and SELECT on exactly the tables and views of
API_GRANTS in the database DB_NAME. On the test database DB_TEST_NAME (database.conf) it holds CONNECT only, because the integration
tests build and drop a schema per test and grant the rest themselves; the full grants apply there if its public tables exist. Each step
checks first and prints "already ..." or "created". Exits 1 when a step failed.

  1 PostgreSQL reachable
  2 secrets file API_SECRETS_FILE (root:SERVICE_GROUP, mode FILE_MODE): password generated once, then reused
  3 role (login only; no superuser, no create-database, no create-role)
  4 grants per database: CONNECT, USAGE on schema public, SELECT on the listed objects, nothing else on any table or view
    (test database without the public tables: CONNECT only)
  5 self-check as the role: every listed object can be read, an unlisted table cannot, INSERT, UPDATE, DELETE and TRUNCATE are refused,
    CREATE TABLE is refused (a warning on PostgreSQL before 15, where PUBLIC may create in schema public); every probe is rolled back

This role is separate from the sync role of setup-database.sh. The password is never on a command line, in SQL text, in the server log
or on the screen: psql runs as the postgres OS user through sudo with the SQL on its standard input, the password reaches the server
only as a SCRAM-SHA-256 verifier, and the self-check reads it from a temporary password file (mode 0600).

  --check            change nothing; report what exists
  --reset-password   new password for the existing role (new secrets file; run api-setup.sh afterwards to refresh the env file)
USAGE
}

pg_admin() { # psql as the postgres OS user; SQL arrives on stdin or through -c
  if [ "$(id -u)" -eq 0 ]; then (cd / && runuser -u postgres -- psql -X -q -tA -v ON_ERROR_STOP=1 "$@")
  else (cd / && sudo -u postgres psql -X -q -tA -v ON_ERROR_STOP=1 "$@"); fi
}

secret_get() { prv_read "$API_SECRETS_FILE" | grep -E "^$1=" | head -n1 | cut -d= -f2- || true; }

role_exists() { [ "$(pg_admin -d postgres -c "SELECT 1 FROM pg_roles WHERE rolname='$API_ROLE'")" = "1" ]; }

databases() { printf '%s\n' "$DB_NAME"; [ -z "$DB_TEST_NAME" ] || printf '%s\n' "$DB_TEST_NAME"; }

step_pg() {
  if pg_isready -q -h "$DB_HOST" -p "$DB_PORT"; then log "[1/5] PostgreSQL: already reachable on $DB_HOST:$DB_PORT"; return 0; fi
  error "[1/5] PostgreSQL is not reachable on $DB_HOST:$DB_PORT; run install-prerequisites.sh and setup-database.sh"
  return 1
}

secrets_ok() { [ "$(prv_stat "$API_SECRETS_FILE")" = "$FILE_MODE root:$SERVICE_GROUP" ]; }

step_secrets() {
  local tmp
  if prv_test -f "$API_SECRETS_FILE"; then
    PASSWORD="$(secret_get CATALOG_API_PASSWORD)"
    if [ -n "$PASSWORD" ] && [ "$RESET" -eq 0 ]; then
      if secrets_ok; then log "[2/5] secrets file: already has a password ($API_SECRETS_FILE)"; return 0; fi
      [ "$CHECK_ONLY" -eq 0 ] || { warn "[2/5] secrets file: is $(prv_stat "$API_SECRETS_FILE"), expected $FILE_MODE root:$SERVICE_GROUP"; return 1; }
      prv chown "root:$SERVICE_GROUP" "$API_SECRETS_FILE" && prv chmod "$FILE_MODE" "$API_SECRETS_FILE" || { error "[2/5] cannot fix $API_SECRETS_FILE"; return 1; }
      log "[2/5] secrets file: set to root:$SERVICE_GROUP mode $FILE_MODE"; return 0
    fi
  fi
  [ "$CHECK_ONLY" -eq 0 ] || { warn "[2/5] secrets file: missing or reset requested ($API_SECRETS_FILE)"; return 1; }
  prv_test -d "$CONF_DIR" || { error "[2/5] $CONF_DIR is missing: run setup-database.sh first"; return 1; }
  if [ "$RESET" -eq 0 ] && role_exists; then RESET=1; warn "[2/5] role $API_ROLE exists without a stored password: its password is reset"; fi
  PASSWORD="$(python3 -I "$SCRAM_PY" password "$PASSWORD_BYTES")" && [ -n "$PASSWORD" ] || { error "[2/5] could not generate a password"; return 1; }
  private_tmp || { error "[2/5] cannot create a temporary file"; return 1; }
  tmp="$PRIVATE_TMP"
  {
    printf 'CATALOG_API_ROLE=%s\n' "$API_ROLE"
    printf 'CATALOG_API_DB_HOST=%s\n' "$DB_HOST"
    printf 'CATALOG_API_DB_PORT=%s\n' "$DB_PORT"
    printf 'CATALOG_API_PASSWORD=%s\n' "$PASSWORD"
  } >"$tmp"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$tmp" "$API_SECRETS_FILE" || { error "[2/5] cannot save $API_SECRETS_FILE"; return 1; }
  log "[2/5] secrets file: created ($API_SECRETS_FILE, root:$SERVICE_GROUP mode $FILE_MODE)"
}

step_role() {
  local exists=0 verifier
  role_exists && exists=1
  if [ "$exists" -eq 1 ] && [ "$RESET" -eq 0 ]; then log "[3/5] role $API_ROLE: already exists"; return 0; fi
  if [ "$exists" -eq 0 ] && [ "$CHECK_ONLY" -eq 1 ]; then warn "[3/5] role $API_ROLE: missing"; return 1; fi
  [ -n "$PASSWORD" ] || { error "[3/5] no password available for role $API_ROLE"; return 1; }
  verifier="$(printf '%s\n' "$PASSWORD" | python3 -I "$SCRAM_PY" verifier "$SCRAM_ITERATIONS")" || { error "[3/5] could not hash the password"; return 1; }
  if [ "$exists" -eq 0 ]; then
    printf "CREATE ROLE %s LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD '%s';\n" "$API_ROLE" "$verifier" | pg_admin -d postgres || { error "[3/5] role $API_ROLE: create failed"; return 1; }
    log "[3/5] role $API_ROLE: created"
  else
    printf "ALTER ROLE %s PASSWORD '%s';\n" "$API_ROLE" "$verifier" | pg_admin -d postgres || { error "[3/5] role $API_ROLE: password change failed"; return 1; }
    log "[3/5] role $API_ROLE: password reset"
  fi
}

expected_privileges() { # "name:SELECT" per listed object plus the connection privileges, sorted
  { local g; IFS=',' read -ra g <<<"$API_GRANTS"; for g in "${g[@]}"; do echo "$g:SELECT"; done; echo "database:CONNECT"; echo "schema:USAGE"; } | LC_ALL=C sort
}

actual_privileges() { # database -> what the role holds on tables and views of schema public, the database and the schema
  pg_admin -d "$1" <<SQL | LC_ALL=C sort
SELECT c.relname || ':' || p.priv
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  CROSS JOIN (VALUES ('SELECT'),('INSERT'),('UPDATE'),('DELETE'),('TRUNCATE'),('REFERENCES'),('TRIGGER')) AS p(priv)
 WHERE n.nspname = 'public' AND c.relkind IN ('r','v','m','p') AND has_table_privilege('$API_ROLE', c.oid, p.priv);
SELECT 'database:CONNECT' WHERE has_database_privilege('$API_ROLE', current_database(), 'CONNECT');
SELECT 'schema:USAGE' WHERE has_schema_privilege('$API_ROLE', 'public', 'USAGE');
SQL
}

missing_objects() { # database -> listed objects that do not exist there
  local g
  IFS=',' read -ra g <<<"$API_GRANTS"
  printf '%s\n' "${g[@]}" | pg_admin -d "$1" -c "SELECT 1" >/dev/null 2>&1 || return 1
  for g in "${g[@]}"; do [ "$(pg_admin -d "$1" -c "SELECT to_regclass('public.$g') IS NOT NULL")" = "t" ] || printf '%s ' "$g"; done
}

grant_sql() { # database
  local g list
  IFS=',' read -ra g <<<"$API_GRANTS"
  list="$(IFS=,; echo "${g[*]}")"
  cat <<SQL
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM $API_ROLE;
GRANT CONNECT ON DATABASE $1 TO $API_ROLE;
GRANT USAGE ON SCHEMA public TO $API_ROLE;
GRANT SELECT ON $list TO $API_ROLE;
SQL
}

connect_only() { # test database without the public tables: CONNECT on the database, nothing else
  local db="$1" has
  has="$(pg_admin -d postgres -c "SELECT has_database_privilege('$API_ROLE', '$db', 'CONNECT')")"
  if [ "$has" = "t" ]; then log "[4/5] database $db: already CONNECT only (no public tables)"; return 0; fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "[4/5] database $db: CONNECT missing"; return 1; fi
  printf 'GRANT CONNECT ON DATABASE %s TO %s;\n' "$db" "$API_ROLE" | pg_admin -d postgres >/dev/null || { error "[4/5] database $db: CONNECT grant failed"; return 1; }
  has="$(pg_admin -d postgres -c "SELECT has_database_privilege('$API_ROLE', '$db', 'CONNECT')")"
  [ "$has" = "t" ] || { error "[4/5] database $db: CONNECT not in effect after the grant"; return 1; }
  log "[4/5] database $db: created CONNECT (no public tables)"
}

step_grants() {
  local db miss now want rc=0
  want="$(expected_privileges)"
  for db in $(databases); do
    if [ "$(pg_admin -d postgres -c "SELECT 1 FROM pg_database WHERE datname='$db'")" != "1" ]; then warn "[4/5] database $db: does not exist"; [ "$db" = "$DB_NAME" ] && rc=1; continue; fi
    miss="$(missing_objects "$db")"
    if [ -n "$miss" ]; then
      if [ "$db" = "$DB_NAME" ]; then error "[4/5] database $db: missing ${miss}; run ./cat-ctl.sh migrate first"; rc=1
      else connect_only "$db" || rc=1; fi
      continue
    fi
    now="$(actual_privileges "$db")"
    if [ "$now" = "$want" ]; then log "[4/5] database $db: grants already exactly SELECT on $API_GRANTS"; continue; fi
    if [ "$CHECK_ONLY" -eq 1 ]; then warn "[4/5] database $db: grants differ from the list in $(basename "$API_CONF")"; rc=1; continue; fi
    grant_sql "$db" | pg_admin -d "$db" >/dev/null || { error "[4/5] database $db: grant failed"; rc=1; continue; }
    log "[4/5] database $db: created grants (SELECT on $API_GRANTS)"
  done
  return $rc
}

as_role() { # database, SQL on stdin: runs psql as the role with the stored password; the password file is mode 0600
  PGPASSFILE="$PGPASS" psql -X -q -tA -h "$DB_HOST" -p "$DB_PORT" -U "$API_ROLE" -d "$1" -v ON_ERROR_STOP=1 -f - 2>&1
}

probe_refused() { # database, label, SQL: passes when the SQL fails with permission denied; rolled back in any case
  local out
  out="$(printf 'BEGIN;\n%s\nROLLBACK;\n' "$3" | as_role "$1")"
  case "$out" in *"permission denied"*) log "    PASS $2 refused"; return 0 ;; esac
  error "    FAIL $2 was not refused"; return 1
}

step_selfcheck() {
  local db g rc=0 out other
  [ -n "$PASSWORD" ] || PASSWORD="$(secret_get CATALOG_API_PASSWORD)"
  [ -n "$PASSWORD" ] || { error "[5/5] no password to test with"; return 1; }
  PGPASS="$(umask 077; mktemp)" || { error "[5/5] cannot create a temporary password file"; return 1; }
  for db in $(databases); do
    [ -z "$(missing_objects "$db")" ] || continue
    printf '%s:%s:%s:%s:%s\n' "$DB_HOST" "$DB_PORT" "$db" "$API_ROLE" "$PASSWORD" >"$PGPASS"
    if [ "$(printf 'SELECT 1;\n' | as_role "$db")" != "1" ]; then error "[5/5] login as $API_ROLE to $db failed: run with --reset-password"; rc=1; continue; fi
    IFS=',' read -ra g <<<"$API_GRANTS"
    for g in "${g[@]}"; do
      out="$(printf 'SELECT 1 FROM %s LIMIT 1;\n' "$g" | as_role "$db")"
      case "$out" in *"denied"*|*ERROR*) error "    FAIL $db: read of $g refused"; rc=1 ;; esac
    done
    other="robot_snapshot_entry"
    probe_refused "$db" "$db: read of $other" "SELECT 1 FROM $other LIMIT 1;" || rc=1
    probe_refused "$db" "$db: INSERT" "INSERT INTO robot DEFAULT VALUES;" || rc=1
    probe_refused "$db" "$db: UPDATE" "UPDATE bundle_version SET stage_rank = stage_rank WHERE false;" || rc=1
    probe_refused "$db" "$db: DELETE" "DELETE FROM sbom WHERE false;" || rc=1
    probe_refused "$db" "$db: TRUNCATE" "TRUNCATE release_note;" || rc=1
    out="$(printf 'BEGIN;\nCREATE TABLE catalog_api_probe (x int);\nROLLBACK;\n' | as_role "$db")"
    case "$out" in *"permission denied"*) log "    PASS $db: CREATE TABLE refused" ;; *) warn "    $db: CREATE TABLE is allowed in schema public (PostgreSQL before 15 lets PUBLIC create there); the server never runs it" ;; esac
  done
  rm -f "$PGPASS"; PGPASS=""
  [ "$rc" -eq 0 ] && log "[5/5] self-check as $API_ROLE: passed" || error "[5/5] self-check as $API_ROLE: failed"
  return $rc
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) load_api_conf; usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      --reset-password) RESET=1; shift ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  [ "$CHECK_ONLY" -eq 1 ] && [ "$RESET" -eq 1 ] && { error "--check and --reset-password cannot be combined"; exit 2; }
  load_api_conf
  trap 'cleanup_tmp; [ -z "$PGPASS" ] || rm -f "$PGPASS"' EXIT
  local rc=0
  step_pg || exit 1
  step_secrets || rc=1
  if [ "$rc" -eq 0 ] || [ "$CHECK_ONLY" -eq 1 ]; then
    step_role || rc=1
    if [ "$rc" -eq 0 ] || [ "$CHECK_ONLY" -eq 1 ]; then step_grants || rc=1; fi
    if [ "$CHECK_ONLY" -eq 0 ] && [ "$rc" -eq 0 ]; then step_selfcheck || rc=1; fi
  fi
  [ "$rc" -eq 0 ] && log "done: role $API_ROLE is ready" || error "not ready; see the lines above"
  exit "$rc"
}

main "$@"

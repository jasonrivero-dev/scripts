#!/usr/bin/env bash
# Creates the catalog PostgreSQL role and database on the host cluster, stores the password, wires the env file; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"

CONF="$SCRIPT_DIR/database.conf"
SCRAM_PY="$SCRIPT_DIR/scram-verifier.py"
SECRETS_DIR_MODE=700
SECRETS_FILE_MODE=600

DB_ROLE=""; DB_NAME=""; DB_HOST=""; DB_PORT=""; SECRETS_FILE=""; ENV_FILE=""; ENV_KEY=""; PASSWORD_BYTES=""; SCRAM_ITERATIONS=""
CHECK_ONLY=0; RESET=0; ENV_OVERRIDE=""
PASSWORD=""; FAILED=0; PGPASS=""
SUDO_PG=()

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check] [--reset-password] [--env-file PATH]
       $(basename "$0") -h | --help

Creates the PostgreSQL role and database named in $(basename "$CONF") on the host cluster, then connects as the
role to verify it. Each step checks first and prints "already ..." or "created". Exits 1 if a step failed.

  1 PostgreSQL reachable on DB_HOST:DB_PORT
  2 secrets file (SECRETS_FILE, mode 0600 in a 0700 directory): password generated once, then reused
  3 role (login only; no superuser, no create-database, no create-role)
  4 database owned by the role; connections from PUBLIC revoked
  5 connect as the role over TCP with the stored password
  6 env file: ENV_KEY=<connection URL> written or replaced in ENV_FILE (created from ENV_FILE.example when missing)

The password is never put on a command line, in SQL text, in the server log or on the screen: psql
runs as the postgres OS user through sudo with the SQL on its standard input, the password reaches
the server only as a SCRAM-SHA-256 verifier, the login check reads it from a temporary password
file (mode 0600), and the env file is rewritten by the shell itself.

  --check             change nothing; report what exists
  --reset-password    new password for an existing role (new secrets file and env file value)
  --env-file PATH     env file to update instead of ENV_FILE
USAGE
}

load_conf() {
  local line key val k
  [ -f "$CONF" ] || { error "missing $CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      DB_ROLE|DB_NAME|DB_HOST|DB_PORT|SECRETS_FILE|ENV_FILE|ENV_KEY|PASSWORD_BYTES|SCRAM_ITERATIONS) printf -v "$key" '%s' "$val" ;;
      *) error "unknown key in $CONF: $key"; exit 1 ;;
    esac
  done <"$CONF"
  for k in DB_ROLE DB_NAME DB_HOST DB_PORT SECRETS_FILE ENV_KEY PASSWORD_BYTES SCRAM_ITERATIONS; do
    [ -n "${!k}" ] || { error "$CONF is missing $k"; exit 1; }
  done
  [[ "$DB_ROLE" =~ ^[a-z_][a-z0-9_]*$ && "$DB_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || { error "DB_ROLE and DB_NAME must be plain lowercase identifiers"; exit 1; }
  [[ "$DB_PORT" =~ ^[0-9]+$ && "$PASSWORD_BYTES" =~ ^[1-9][0-9]*$ && "$SCRAM_ITERATIONS" =~ ^[1-9][0-9]*$ ]] || { error "DB_PORT, PASSWORD_BYTES and SCRAM_ITERATIONS must be numbers"; exit 1; }
  SECRETS_FILE="$REPO_ROOT/$SECRETS_FILE"
  [ -n "$ENV_OVERRIDE" ] && ENV_FILE="$ENV_OVERRIDE"
  ENV_FILE="${ENV_FILE/#\$HOME/$HOME}"
}

pg_admin() { # psql as the postgres OS user; SQL arrives on stdin or through -tAc
  if [ "$(id -u)" -eq 0 ]; then (cd / && runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 -d postgres "$@")
  else (cd / && sudo -u postgres psql -X -q -v ON_ERROR_STOP=1 -d postgres "$@"); fi
}

secret_get() { # key -> value of KEY=value in the secrets file
  grep -E "^$1=" "$SECRETS_FILE" 2>/dev/null | head -n1 | cut -d= -f2- || true
}

cleanup() { [ -n "$PGPASS" ] && rm -f "$PGPASS"; }

step_pg_reachable() {
  if pg_isready -q -h "$DB_HOST" -p "$DB_PORT"; then log "[1/6] PostgreSQL: already reachable on $DB_HOST:$DB_PORT"; return 0; fi
  error "[1/6] PostgreSQL is not reachable on $DB_HOST:$DB_PORT; run install-prerequisites.sh and start the postgresql service"
  return 1
}

step_secrets() {
  local dir tmp
  dir="$(dirname "$SECRETS_FILE")"
  if [ -f "$SECRETS_FILE" ]; then
    [ "$(stat -c '%a' "$SECRETS_FILE")" = "$SECRETS_FILE_MODE" ] || { error "[2/6] $SECRETS_FILE is mode $(stat -c '%a' "$SECRETS_FILE"), not 0600 - refusing"; return 1; }
    PASSWORD="$(secret_get CATALOG_DB_PASSWORD)"
  fi
  if [ -n "$PASSWORD" ] && [ "$RESET" -eq 0 ]; then log "[2/6] secrets file: already has a password ($SECRETS_FILE)"; return 0; fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "[2/6] secrets file: missing or reset requested ($SECRETS_FILE)"; return 1; fi
  if [ "$RESET" -eq 0 ] && role_exists; then
    error "[2/6] role $DB_ROLE exists but $SECRETS_FILE has no password for it; run with --reset-password"; return 1
  fi
  PASSWORD="$(python3 -I "$SCRAM_PY" password "$PASSWORD_BYTES")" && [ -n "$PASSWORD" ] || { error "[2/6] could not generate a password"; return 1; }
  (umask 077; mkdir -p "$dir") && chmod "$SECRETS_DIR_MODE" "$dir" || { error "[2/6] cannot create $dir"; return 1; }
  tmp="$(umask 077; mktemp "$dir/.DB.secrets.XXXXXX")" || { error "[2/6] cannot write in $dir"; return 1; }
  {
    printf 'CATALOG_DB_ROLE=%s\n' "$DB_ROLE"
    printf 'CATALOG_DB_NAME=%s\n' "$DB_NAME"
    printf 'CATALOG_DB_HOST=%s\n' "$DB_HOST"
    printf 'CATALOG_DB_PORT=%s\n' "$DB_PORT"
    printf 'CATALOG_DB_PASSWORD=%s\n' "$PASSWORD"
  } >"$tmp"
  chmod "$SECRETS_FILE_MODE" "$tmp" && mv -f "$tmp" "$SECRETS_FILE" || { rm -f "$tmp"; error "[2/6] cannot save $SECRETS_FILE"; return 1; }
  log "[2/6] secrets file: created ($SECRETS_FILE)"
}

role_exists() { [ "$(pg_admin -tAc "SELECT 1 FROM pg_roles WHERE rolname='$DB_ROLE'")" = "1" ]; }

step_role() {
  local exists=0 verifier
  role_exists && exists=1
  if [ "$exists" -eq 1 ] && [ "$RESET" -eq 0 ]; then log "[3/6] role $DB_ROLE: already exists"; return 0; fi
  if [ "$exists" -eq 0 ] && [ "$CHECK_ONLY" -eq 1 ]; then warn "[3/6] role $DB_ROLE: missing"; return 1; fi
  [ -n "$PASSWORD" ] || { error "[3/6] no password available for role $DB_ROLE"; return 1; }
  verifier="$(printf '%s\n' "$PASSWORD" | python3 -I "$SCRAM_PY" verifier "$SCRAM_ITERATIONS")" || { error "[3/6] could not hash the password"; return 1; }
  if [ "$exists" -eq 0 ]; then
    printf "CREATE ROLE %s LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD '%s';\n" "$DB_ROLE" "$verifier" | pg_admin || { error "[3/6] role $DB_ROLE: create failed"; return 1; }
    log "[3/6] role $DB_ROLE: created"
  else
    printf "ALTER ROLE %s PASSWORD '%s';\n" "$DB_ROLE" "$verifier" | pg_admin || { error "[3/6] role $DB_ROLE: password change failed"; return 1; }
    log "[3/6] role $DB_ROLE: password reset"
  fi
}

step_database() {
  if [ "$(pg_admin -tAc "SELECT 1 FROM pg_database WHERE datname='$DB_NAME'")" = "1" ]; then
    log "[4/6] database $DB_NAME: already exists"
  elif [ "$CHECK_ONLY" -eq 1 ]; then
    warn "[4/6] database $DB_NAME: missing"; return 1
  else
    pg_admin -c "CREATE DATABASE $DB_NAME OWNER $DB_ROLE" || { error "[4/6] database $DB_NAME: create failed"; return 1; }
    log "[4/6] database $DB_NAME: created (owner $DB_ROLE)"
  fi
  [ "$CHECK_ONLY" -eq 1 ] || pg_admin -c "REVOKE CONNECT ON DATABASE $DB_NAME FROM PUBLIC" >/dev/null || { error "[4/6] could not revoke public access"; return 1; }
}

step_verify() {
  [ -n "$PASSWORD" ] || { error "[5/6] no password to test with"; return 1; }
  PGPASS="$(umask 077; mktemp)" || { error "[5/6] cannot create a temporary password file"; return 1; }
  printf '%s:%s:%s:%s:%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_ROLE" "$PASSWORD" >"$PGPASS"
  if [ "$(PGPASSFILE="$PGPASS" psql -X -q -tA -h "$DB_HOST" -p "$DB_PORT" -U "$DB_ROLE" -d "$DB_NAME" -c 'SELECT 1' 2>/dev/null)" = "1" ]; then
    log "[5/6] login as $DB_ROLE to $DB_NAME over $DB_HOST:$DB_PORT: verified"; return 0
  fi
  error "[5/6] login as $DB_ROLE failed: the stored password does not match the role; run with --reset-password"
  return 1
}

step_env_file() {
  local url line found=0 current="" tmp
  if [ -z "$ENV_FILE" ]; then log "[6/6] env file: not configured, skipped"; return 0; fi
  if [ ! -f "$ENV_FILE" ]; then
    if [ "$CHECK_ONLY" -eq 0 ] && [ -f "$ENV_FILE.example" ]; then
      (umask 077; cp "$ENV_FILE.example" "$ENV_FILE") || { error "[6/6] cannot create $ENV_FILE from $ENV_FILE.example"; return 1; }
      log "[6/6] env file: created from $ENV_FILE.example"
    else
      warn "[6/6] env file $ENV_FILE not found and no $ENV_FILE.example next to it, skipped"; return 0
    fi
  fi
  url="postgres://$DB_ROLE:$PASSWORD@$DB_HOST:$DB_PORT/$DB_NAME"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$ENV_KEY="*) found=1; current="${line#*=}" ;; esac
  done <"$ENV_FILE"
  if [ "$found" -eq 1 ] && [ "$current" = "$url" ] && [ "$(stat -c '%a' "$ENV_FILE")" = "$SECRETS_FILE_MODE" ]; then
    log "[6/6] env file: already has $ENV_KEY ($ENV_FILE)"; return 0
  fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "[6/6] env file: $ENV_KEY is not set to the current URL ($ENV_FILE)"; return 1; fi
  tmp="$(umask 077; mktemp "$ENV_FILE.XXXXXX")" || { error "[6/6] cannot write next to $ENV_FILE"; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$ENV_KEY="*) printf '%s=%s\n' "$ENV_KEY" "$url" ;; *) printf '%s\n' "$line" ;; esac
  done <"$ENV_FILE" >"$tmp"
  [ "$found" -eq 1 ] || printf '%s=%s\n' "$ENV_KEY" "$url" >>"$tmp"
  chmod "$SECRETS_FILE_MODE" "$tmp" && mv -f "$tmp" "$ENV_FILE" || { rm -f "$tmp"; error "[6/6] cannot update $ENV_FILE"; return 1; }
  log "[6/6] env file: created $ENV_KEY ($ENV_FILE, mode 0600)"
  if command -v git >/dev/null 2>&1 && git -C "$(dirname "$ENV_FILE")" rev-parse >/dev/null 2>&1 \
      && ! git -C "$(dirname "$ENV_FILE")" check-ignore -q "$(basename "$ENV_FILE")"; then
    warn "$ENV_FILE is not ignored by git; add it to .gitignore before any commit"
  fi
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      --reset-password) RESET=1; shift ;;
      --env-file) [ "$#" -ge 2 ] || { error "--env-file needs a path"; exit 2; }; ENV_OVERRIDE="$2"; shift 2 ;;
      *) error "unknown option: $1"; usage >&2; exit 2 ;;
    esac
  done
  [ "$CHECK_ONLY" -eq 1 ] && [ "$RESET" -eq 1 ] && { error "--check and --reset-password cannot be combined"; exit 2; }
  load_conf
  trap cleanup EXIT
  local rc=0
  step_pg_reachable || exit 1
  step_secrets || rc=1
  if [ "$rc" -eq 0 ] || [ "$CHECK_ONLY" -eq 1 ]; then
    step_role || rc=1
    step_database || rc=1
    if [ "$CHECK_ONLY" -eq 0 ] && [ "$rc" -eq 0 ]; then step_verify || rc=1; fi
    if [ "$rc" -eq 0 ]; then step_env_file || rc=1; fi
  fi
  [ "$rc" -eq 0 ] && log "done: role $DB_ROLE and database $DB_NAME are ready" || error "not ready; see the lines above"
  exit "$rc"
}

main "$@"

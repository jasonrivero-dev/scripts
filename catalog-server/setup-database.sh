#!/usr/bin/env bash
# Creates the catalog PostgreSQL role and database on the host cluster, stores the password, wires the env file; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

CONF="$SCRIPT_DIR/database.conf"
SCRAM_PY="$SCRIPT_DIR/scram-verifier.py"

DB_ROLE=""; DB_NAME=""; DB_TEST_NAME=""; DB_HOST=""; DB_PORT=""; SECRETS_FILE=""; ENV_FILE=""; ENV_KEY=""; PASSWORD_BYTES=""; SCRAM_ITERATIONS=""
SERVICE_GROUP=""; CONF_DIR=""; LEGACY_CONF_DIR=""; LEGACY_SECRETS_FILE=""; CONF_DIR_MODE=""; FILE_MODE=""
CHECK_ONLY=0; RESET=0; ENV_OVERRIDE=""
PASSWORD=""; FAILED=0; PGPASS=""; PRIVATE_TMP=""; TMPFILES=()

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check] [--reset-password] [--env-file PATH]
       $(basename "$0") -h | --help

Creates the PostgreSQL role and databases named in $(basename "$CONF") on the host cluster, then connects as the
role to verify it. Each step checks first and prints "already ..." or "created". Exits 1 if a step failed.

  1 PostgreSQL reachable on DB_HOST:DB_PORT
  2 group SERVICE_GROUP and directory CONF_DIR (root:SERVICE_GROUP, mode CONF_DIR_MODE), as the package sets them;
    the parent of CONF_DIR is created root:root 755 only when missing and never changed
  3 secrets file (SECRETS_FILE, root:SERVICE_GROUP, mode FILE_MODE): password generated once, then reused; for a role that
    exists without it, the password of LEGACY_SECRETS_FILE when it still logs in, otherwise an automatic reset
  4 role (login only; no superuser, no create-database, no create-role)
  5 databases DB_NAME and DB_TEST_NAME owned by the role; connections from PUBLIC revoked
  6 connect as the role over TCP with the stored password
  7 env file: ENV_KEY=<connection URL> written or replaced in ENV_FILE (root:SERVICE_GROUP, mode FILE_MODE)

Files in CONF_DIR are written through sudo. The password is never put on a command line, in SQL text, in the server
log or on the screen: psql runs as the postgres OS user through sudo with the SQL on its standard input, the password
reaches the server only as a SCRAM-SHA-256 verifier, the login check reads it from a temporary password file (mode
0600), and the env file is rewritten by the shell itself.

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
      DB_ROLE|DB_NAME|DB_TEST_NAME|DB_HOST|DB_PORT|SERVICE_GROUP|CONF_DIR|LEGACY_CONF_DIR|LEGACY_SECRETS_FILE|CONF_DIR_MODE|SECRETS_FILE|ENV_FILE|ENV_KEY|FILE_MODE|PASSWORD_BYTES|SCRAM_ITERATIONS) printf -v "$key" '%s' "$val" ;;
      *) error "unknown key in $CONF: $key"; exit 1 ;;
    esac
  done <"$CONF"
  for k in DB_ROLE DB_NAME DB_HOST DB_PORT SERVICE_GROUP CONF_DIR CONF_DIR_MODE SECRETS_FILE ENV_FILE ENV_KEY FILE_MODE PASSWORD_BYTES SCRAM_ITERATIONS; do
    [ -n "${!k}" ] || { error "$CONF is missing $k"; exit 1; }
  done
  [[ "$DB_ROLE" =~ ^[a-z_][a-z0-9_]*$ && "$DB_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || { error "DB_ROLE and DB_NAME must be plain lowercase identifiers"; exit 1; }
  [ -z "$DB_TEST_NAME" ] || [[ "$DB_TEST_NAME" =~ ^[a-z_][a-z0-9_]*$ && "$DB_TEST_NAME" != "$DB_NAME" ]] || { error "DB_TEST_NAME must be a plain lowercase identifier, different from DB_NAME"; exit 1; }
  [[ "$SERVICE_GROUP" =~ ^[a-z_][a-z0-9_-]*$ && "$CONF_DIR_MODE" =~ ^[0-7]{3,4}$ && "$FILE_MODE" =~ ^[0-7]{3,4}$ ]] || { error "SERVICE_GROUP, CONF_DIR_MODE and FILE_MODE are not valid"; exit 1; }
  case "$CONF_DIR$SECRETS_FILE" in /*/*/*/*) ;; *) error "CONF_DIR and SECRETS_FILE must be absolute paths"; exit 1 ;; esac
  [ "$(dirname "$SECRETS_FILE")" = "$CONF_DIR" ] || { error "SECRETS_FILE must be directly in CONF_DIR"; exit 1; }
  [[ "$DB_PORT" =~ ^[0-9]+$ && "$PASSWORD_BYTES" =~ ^[1-9][0-9]*$ && "$SCRAM_ITERATIONS" =~ ^[1-9][0-9]*$ ]] || { error "DB_PORT, PASSWORD_BYTES and SCRAM_ITERATIONS must be numbers"; exit 1; }
  [ -n "$ENV_OVERRIDE" ] && ENV_FILE="$ENV_OVERRIDE"
}

pg_admin() { # psql as the postgres OS user; SQL arrives on stdin or through -tAc
  if [ "$(id -u)" -eq 0 ]; then (cd / && runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 -d postgres "$@")
  else (cd / && sudo -u postgres psql -X -q -v ON_ERROR_STOP=1 -d postgres "$@"); fi
}

secret_get() { # key -> value of KEY=value in the secrets file
  prv_read "$SECRETS_FILE" | grep -E "^$1=" | head -n1 | cut -d= -f2- || true
}

cleanup() { local f; [ -n "$PGPASS" ] && rm -f "$PGPASS"; for f in ${TMPFILES[@]+"${TMPFILES[@]}"}; do rm -f "$f"; done; return 0; }

private_tmp() { PRIVATE_TMP="$(umask 077; mktemp)" || return 1; TMPFILES+=("$PRIVATE_TMP"); }

# Installs a private temp file as DEST owned root:SERVICE_GROUP with FILE_MODE.
install_protected() {
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$1" "$2"
}

file_ok() { [ "$(prv_stat "$1")" = "$FILE_MODE root:$SERVICE_GROUP" ]; }

step_pg_reachable() {
  if pg_isready -q -h "$DB_HOST" -p "$DB_PORT"; then log "[1/7] PostgreSQL: already reachable on $DB_HOST:$DB_PORT"; return 0; fi
  error "[1/7] PostgreSQL is not reachable on $DB_HOST:$DB_PORT; run install-prerequisites.sh and start the postgresql service"
  return 1
}

step_group_dir() {
  local st parent
  if getent group "$SERVICE_GROUP" >/dev/null 2>&1; then log "[2/7] group $SERVICE_GROUP: already exists"
  elif [ "$CHECK_ONLY" -eq 1 ]; then warn "[2/7] group $SERVICE_GROUP: missing"; return 1
  else
    prv groupadd --system "$SERVICE_GROUP" || { error "[2/7] group $SERVICE_GROUP: create failed"; return 1; }
    log "[2/7] group $SERVICE_GROUP: created"
  fi
  if prv_test -L "$CONF_DIR"; then error "[2/7] refusing: $CONF_DIR is a symbolic link"; return 1; fi
  parent="$(dirname "$CONF_DIR")"
  if prv_test -d "$parent"; then log "[2/7] $parent: already exists (left as it is)"
  elif [ "$CHECK_ONLY" -eq 1 ]; then warn "[2/7] $parent: missing"
  else
    prv install -d -o root -g root -m 755 "$parent" || { error "[2/7] $parent: create failed"; return 1; }
    log "[2/7] $parent: created (root:root, mode 755)"
  fi
  if [ -n "$LEGACY_CONF_DIR" ] && prv_test -d "$LEGACY_CONF_DIR"; then warn "[2/7] $LEGACY_CONF_DIR exists from an earlier layout; it is not used and not touched: review and remove it by hand"; fi
  if ! prv_test -d "$CONF_DIR"; then
    if [ "$CHECK_ONLY" -eq 1 ]; then warn "[2/7] $CONF_DIR: missing"; return 1; fi
    prv install -d -o root -g "$SERVICE_GROUP" -m "$CONF_DIR_MODE" "$CONF_DIR" || { error "[2/7] $CONF_DIR: create failed"; return 1; }
    log "[2/7] $CONF_DIR: created (root:$SERVICE_GROUP, mode $CONF_DIR_MODE)"; return 0
  fi
  st="$(prv_stat "$CONF_DIR")"
  case "$st" in *" root:"*) ;; *) error "[2/7] refusing: $CONF_DIR is not owned by root ($st)"; return 1 ;; esac
  if [ "$st" = "$CONF_DIR_MODE root:$SERVICE_GROUP" ]; then log "[2/7] $CONF_DIR: already root:$SERVICE_GROUP mode $CONF_DIR_MODE"; return 0; fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "[2/7] $CONF_DIR: is $st, expected $CONF_DIR_MODE root:$SERVICE_GROUP"; return 1; fi
  prv chown "root:$SERVICE_GROUP" "$CONF_DIR" && prv chmod "$CONF_DIR_MODE" "$CONF_DIR" || { error "[2/7] cannot fix $CONF_DIR"; return 1; }
  log "[2/7] $CONF_DIR: set to root:$SERVICE_GROUP mode $CONF_DIR_MODE (was $st)"
}

step_secrets() {
  local tmp
  if prv_test -f "$SECRETS_FILE"; then
    PASSWORD="$(secret_get CATALOG_DB_PASSWORD)"
    if [ -n "$PASSWORD" ] && [ "$RESET" -eq 0 ]; then
      if file_ok "$SECRETS_FILE"; then log "[3/7] secrets file: already has a password ($SECRETS_FILE)"; return 0; fi
      if [ "$CHECK_ONLY" -eq 1 ]; then warn "[3/7] secrets file: is $(prv_stat "$SECRETS_FILE"), expected $FILE_MODE root:$SERVICE_GROUP"; return 1; fi
      prv chown "root:$SERVICE_GROUP" "$SECRETS_FILE" && prv chmod "$FILE_MODE" "$SECRETS_FILE" || { error "[3/7] cannot fix $SECRETS_FILE"; return 1; }
      log "[3/7] secrets file: set to root:$SERVICE_GROUP mode $FILE_MODE"; return 0
    fi
  fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "[3/7] secrets file: missing or reset requested ($SECRETS_FILE)"; return 1; fi
  if [ "$RESET" -eq 0 ] && role_exists; then
    adopt_legacy_secrets && return 0
    RESET=1
    warn "[3/7] role $DB_ROLE exists but no stored password works for it: its password is reset automatically (anything still using the old password must be updated)"
  fi
  PASSWORD="$(python3 -I "$SCRAM_PY" password "$PASSWORD_BYTES")" && [ -n "$PASSWORD" ] || { error "[3/7] could not generate a password"; return 1; }
  write_secrets_file || return 1
  log "[3/7] secrets file: created ($SECRETS_FILE, root:$SERVICE_GROUP mode $FILE_MODE)"
}

write_secrets_file() {
  local tmp
  private_tmp || { error "[3/7] cannot create a temporary file"; return 1; }
  tmp="$PRIVATE_TMP"
  {
    printf 'CATALOG_DB_ROLE=%s\n' "$DB_ROLE"
    printf 'CATALOG_DB_NAME=%s\n' "$DB_NAME"
    printf 'CATALOG_DB_HOST=%s\n' "$DB_HOST"
    printf 'CATALOG_DB_PORT=%s\n' "$DB_PORT"
    printf 'CATALOG_DB_PASSWORD=%s\n' "$PASSWORD"
  } >"$tmp"
  install_protected "$tmp" "$SECRETS_FILE" || { error "[3/7] cannot save $SECRETS_FILE"; return 1; }
}

adopt_legacy_secrets() { # reuses the password of the earlier secrets file when it still logs in; leaves that file in place
  local old="$REPO_ROOT/$LEGACY_SECRETS_FILE" line pw=""
  [ -n "$LEGACY_SECRETS_FILE" ] && [ -f "$old" ] && [ ! -L "$old" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do case "$line" in CATALOG_DB_PASSWORD=*) pw="${line#*=}" ;; esac; done <"$old"
  [ -n "$pw" ] || return 1
  if ! login_ok "$pw"; then warn "[3/7] earlier secrets file $old: its password does not work for role $DB_ROLE"; return 1; fi
  PASSWORD="$pw"
  write_secrets_file || return 1
  log "[3/7] secrets file: created from the earlier file $old (password verified; the old file is left in place)"
}

role_exists() { [ "$(pg_admin -tAc "SELECT 1 FROM pg_roles WHERE rolname='$DB_ROLE'")" = "1" ]; }

step_role() {
  local exists=0 verifier
  role_exists && exists=1
  if [ "$exists" -eq 1 ] && [ "$RESET" -eq 0 ]; then log "[4/7] role $DB_ROLE: already exists"; return 0; fi
  if [ "$exists" -eq 0 ] && [ "$CHECK_ONLY" -eq 1 ]; then warn "[4/7] role $DB_ROLE: missing"; return 1; fi
  [ -n "$PASSWORD" ] || { error "[4/7] no password available for role $DB_ROLE"; return 1; }
  verifier="$(printf '%s\n' "$PASSWORD" | python3 -I "$SCRAM_PY" verifier "$SCRAM_ITERATIONS")" || { error "[4/7] could not hash the password"; return 1; }
  if [ "$exists" -eq 0 ]; then
    printf "CREATE ROLE %s LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD '%s';\n" "$DB_ROLE" "$verifier" | pg_admin || { error "[4/7] role $DB_ROLE: create failed"; return 1; }
    log "[4/7] role $DB_ROLE: created"
  else
    printf "ALTER ROLE %s PASSWORD '%s';\n" "$DB_ROLE" "$verifier" | pg_admin || { error "[4/7] role $DB_ROLE: password change failed"; return 1; }
    log "[4/7] role $DB_ROLE: password reset"
  fi
}

ensure_database() { # name
  local name="$1"
  if [ "$(pg_admin -tAc "SELECT 1 FROM pg_database WHERE datname='$name'")" = "1" ]; then
    log "[5/7] database $name: already exists"
  elif [ "$CHECK_ONLY" -eq 1 ]; then
    warn "[5/7] database $name: missing"; return 1
  else
    pg_admin -c "CREATE DATABASE $name OWNER $DB_ROLE" || { error "[5/7] database $name: create failed"; return 1; }
    log "[5/7] database $name: created (owner $DB_ROLE)"
  fi
  [ "$CHECK_ONLY" -eq 1 ] || pg_admin -c "REVOKE CONNECT ON DATABASE $name FROM PUBLIC" >/dev/null || { error "[5/7] could not revoke public access on $name"; return 1; }
}

step_database() {
  local rc=0 n
  for n in "$DB_NAME" ${DB_TEST_NAME:+"$DB_TEST_NAME"}; do ensure_database "$n" || rc=1; done
  return $rc
}

login_ok() { # password: 0 when the role can log in to DB_NAME with it (password file mode 0600, never a command line)
  local pf rc
  pf="$(umask 077; mktemp)" || return 1
  TMPFILES+=("$pf")
  printf '%s:%s:%s:%s:%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_ROLE" "$1" >"$pf"
  [ "$(PGPASSFILE="$pf" psql -X -q -tA -h "$DB_HOST" -p "$DB_PORT" -U "$DB_ROLE" -d "$DB_NAME" -c 'SELECT 1' 2>/dev/null)" = "1" ]; rc=$?
  rm -f "$pf"
  return $rc
}

step_verify() {
  [ -n "$PASSWORD" ] || { error "[6/7] no password to test with"; return 1; }
  if login_ok "$PASSWORD"; then log "[6/7] login as $DB_ROLE to $DB_NAME over $DB_HOST:$DB_PORT: verified"; return 0; fi
  error "[6/7] login as $DB_ROLE failed: the stored password does not match the role; run with --reset-password"
  return 1
}

step_env_file() {
  local url line found=0 current="" tmp content
  url="postgres://$DB_ROLE:$PASSWORD@$DB_HOST:$DB_PORT/$DB_NAME"
  if prv_test -f "$ENV_FILE"; then
    content="$(prv_read "$ENV_FILE"; printf x)"; content="${content%x}"
    while IFS= read -r line || [ -n "$line" ]; do case "$line" in "$ENV_KEY="*) found=1; current="${line#*=}" ;; esac; done <<<"$content"
    if [ "$found" -eq 1 ] && [ "$current" = "$url" ] && file_ok "$ENV_FILE"; then log "[7/7] env file: already has $ENV_KEY ($ENV_FILE)"; return 0; fi
  else
    content=""
  fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "[7/7] env file: $ENV_KEY is not set to the current URL or the file is not root:$SERVICE_GROUP $FILE_MODE ($ENV_FILE)"; return 1; fi
  private_tmp || { error "[7/7] cannot create a temporary file"; return 1; }
  tmp="$PRIVATE_TMP"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$ENV_KEY="*) printf '%s=%s\n' "$ENV_KEY" "$url" ;; *) printf '%s\n' "$line" ;; esac
  done <<<"${content%$'\n'}" >"$tmp"
  [ "$found" -eq 1 ] || printf '%s=%s\n' "$ENV_KEY" "$url" >>"$tmp"
  [ -n "$content" ] || sed -i '/^$/d' "$tmp"
  install_protected "$tmp" "$ENV_FILE" || { error "[7/7] cannot write $ENV_FILE"; return 1; }
  log "[7/7] env file: created $ENV_KEY ($ENV_FILE, root:$SERVICE_GROUP mode $FILE_MODE)"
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
  step_group_dir || rc=1
  if [ "$rc" -eq 0 ] || [ "$CHECK_ONLY" -eq 1 ]; then step_secrets || rc=1; fi
  if [ "$rc" -eq 0 ] || [ "$CHECK_ONLY" -eq 1 ]; then
    step_role || rc=1
    step_database || rc=1
    if [ "$CHECK_ONLY" -eq 0 ] && [ "$rc" -eq 0 ]; then step_verify || rc=1; fi
    if [ "$rc" -eq 0 ]; then step_env_file || rc=1; fi
  fi
  [ "$rc" -eq 0 ] && log "done: role $DB_ROLE and databases ${DB_NAME}${DB_TEST_NAME:+, $DB_TEST_NAME} are ready" || error "not ready; see the lines above"
  exit "$rc"
}

main "$@"

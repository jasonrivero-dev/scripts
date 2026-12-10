#!/usr/bin/env bash
# Installs the catalog read API's public key, config file and env file in /etc/novarc/catalog; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"
source "$SCRIPT_DIR/api-lib.sh"

CHECK_ONLY=0; PASSWORD=""; PRIVATE_TMP=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check]
       $(basename "$0") -h | --help

Puts the three files the catalog server reads into CONF_DIR (database.conf), owned root:SERVICE_GROUP. Values come from $(basename "$API_CONF").
Each step checks first and prints "already ..." or "created". Exits 1 when a step failed.

  1 signing key pair in the state directory (api-keys.sh makes it)
  2 public key: PUBLIC_KEY_INSTALLED, mode PUBLIC_KEY_MODE, the public key of step 1
  3 server config: SERVER_CONF (mode SERVER_CONF_MODE) with bind, issuer, audience, public key path, leeway, pool and log level;
    the database URL is never in this file; a file that differs is replaced after a copy named <file>.bak-<UTC time>
  4 env file: SERVER_ENV (mode FILE_MODE) with SERVER_ENV_KEY=<URL of the read-only role>, from API_SECRETS_FILE (setup-api-role.sh
    makes it); other lines of the file are kept

Files in CONF_DIR are written through sudo. The password is never on a command line or on the screen; the env file is rewritten
by the shell itself. Order: api-keys.sh, setup-api-role.sh, this script, api-token.sh, api-run.sh.

  --check   change nothing; report what exists
USAGE
}

install_file() { # source dest mode
  prv install -o root -g "$SERVICE_GROUP" -m "$3" "$1" "$2"
}

server_conf_text() {
  cat <<TOML
[server]
bind = "$API_BIND"

[auth]
issuer = "$TOKEN_ISSUER"
audience = "$TOKEN_AUDIENCE"
public_key_path = "$CONF_DIR/$PUBLIC_KEY_INSTALLED"
leeway_seconds = $LEEWAY_SECONDS

[database]
max_connections = $DB_MAX_CONNECTIONS
connect_timeout_secs = $DB_CONNECT_TIMEOUT_SECS

[logging]
level = "$LOG_LEVEL"
TOML
}

mode_ok() { [ "$(prv_stat "$1")" = "$2 root:$SERVICE_GROUP" ]; }

step_keys() {
  if state_ready && private_file "$STATE_DIR/$PRIVATE_KEY" "$STATE_FILE_MODE" && [ -f "$STATE_DIR/$PUBLIC_KEY_STATE" ] \
     && [ "$(public_from_private "$STATE_DIR/$PRIVATE_KEY")" = "$(cat "$STATE_DIR/$PUBLIC_KEY_STATE")" ]; then
    log "[1/4] signing key pair: already present ($STATE_DIR)"; return 0
  fi
  error "[1/4] no usable signing key pair in $STATE_DIR: run api-keys.sh"; return 1
}

step_public_key() {
  local dest="$CONF_DIR/$PUBLIC_KEY_INSTALLED" src="$STATE_DIR/$PUBLIC_KEY_STATE"
  prv_test -d "$CONF_DIR" || { error "[2/4] $CONF_DIR is missing: run setup-database.sh first"; return 1; }
  if prv_test -f "$dest" && [ "$(prv_read "$dest")" = "$(cat "$src")" ] && mode_ok "$dest" "$PUBLIC_KEY_MODE"; then log "[2/4] public key: already installed ($dest)"; return 0; fi
  [ "$CHECK_ONLY" -eq 0 ] || { warn "[2/4] public key: missing or different or wrong owner or mode ($dest)"; return 1; }
  install_file "$src" "$dest" "$PUBLIC_KEY_MODE" || { error "[2/4] cannot write $dest"; return 1; }
  log "[2/4] public key: created ($dest, root:$SERVICE_GROUP mode $PUBLIC_KEY_MODE)"
}

step_server_conf() {
  local dest="$CONF_DIR/$SERVER_CONF" want existed=0 stamp
  want="$(server_conf_text)"
  if prv_test -f "$dest"; then
    existed=1
    if [ "$(prv_read "$dest")" = "$want" ] && mode_ok "$dest" "$SERVER_CONF_MODE"; then log "[3/4] server config: already as configured ($dest)"; return 0; fi
  fi
  [ "$CHECK_ONLY" -eq 0 ] || { warn "[3/4] server config: missing or different ($dest)"; return 1; }
  if [ "$existed" -eq 1 ]; then
    stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    prv cp -p "$dest" "$dest.bak-$stamp" || { error "[3/4] cannot back up $dest"; return 1; }
  fi
  private_tmp || { error "[3/4] cannot create a temporary file"; return 1; }
  printf '%s\n' "$want" >"$PRIVATE_TMP"
  install_file "$PRIVATE_TMP" "$dest" "$SERVER_CONF_MODE" || { error "[3/4] cannot write $dest"; return 1; }
  [ "$existed" -eq 0 ] && log "[3/4] server config: created ($dest, root:$SERVICE_GROUP mode $SERVER_CONF_MODE)" || log "[3/4] server config: replaced ($dest; the old file is $dest.bak-$stamp)"
}

step_env() {
  local dest="$CONF_DIR/$SERVER_ENV" url line found=0 current="" content="" tmp
  prv_test -f "$API_SECRETS_FILE" || { error "[4/4] $API_SECRETS_FILE is missing: run setup-api-role.sh first"; return 1; }
  PASSWORD="$(prv_read "$API_SECRETS_FILE" | grep -E '^CATALOG_API_PASSWORD=' | head -n1 | cut -d= -f2-)"
  [ -n "$PASSWORD" ] || { error "[4/4] no CATALOG_API_PASSWORD in $API_SECRETS_FILE: run setup-api-role.sh"; return 1; }
  url="postgres://$API_ROLE:$PASSWORD@$DB_HOST:$DB_PORT/$DB_NAME"
  if prv_test -f "$dest"; then
    content="$(prv_read "$dest"; printf x)"; content="${content%x}"
    while IFS= read -r line || [ -n "$line" ]; do case "$line" in "$SERVER_ENV_KEY="*) found=1; current="${line#*=}" ;; esac; done <<<"$content"
    if [ "$found" -eq 1 ] && [ "$current" = "$url" ] && mode_ok "$dest" "$FILE_MODE"; then log "[4/4] env file: already has $SERVER_ENV_KEY ($dest)"; return 0; fi
  fi
  [ "$CHECK_ONLY" -eq 0 ] || { warn "[4/4] env file: $SERVER_ENV_KEY is not set to the current URL or the file is not root:$SERVICE_GROUP $FILE_MODE ($dest)"; return 1; }
  private_tmp || { error "[4/4] cannot create a temporary file"; return 1; }
  tmp="$PRIVATE_TMP"
  if [ -n "$content" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in "$SERVER_ENV_KEY="*) printf '%s=%s\n' "$SERVER_ENV_KEY" "$url" ;; *) printf '%s\n' "$line" ;; esac
    done <<<"${content%$'\n'}" >"$tmp"
  fi
  [ "$found" -eq 1 ] || printf '%s=%s\n' "$SERVER_ENV_KEY" "$url" >>"$tmp"
  install_file "$tmp" "$dest" "$FILE_MODE" || { error "[4/4] cannot write $dest"; return 1; }
  log "[4/4] env file: created $SERVER_ENV_KEY ($dest, root:$SERVICE_GROUP mode $FILE_MODE)"
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) load_api_conf; usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  load_api_conf
  command -v openssl >/dev/null 2>&1 || { error "openssl is not installed: run install-prerequisites.sh"; exit 1; }
  trap cleanup_tmp EXIT
  local rc=0
  step_keys || exit 1
  step_public_key || rc=1
  step_server_conf || rc=1
  step_env || rc=1
  [ "$rc" -eq 0 ] && log "done: the server reads $CONF_DIR/$SERVER_CONF and $CONF_DIR/$SERVER_ENV; start it with api-run.sh" || error "not ready; see the lines above"
  exit "$rc"
}

main "$@"

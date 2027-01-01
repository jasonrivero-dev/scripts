#!/usr/bin/env bash
# Installs and checks the catalog sync on one host over ssh; every contact with the host goes through host_transport.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/lib/dpkg-wait.sh"
source "$SCRIPT_DIR/lib/deb-content.sh"
source "$SCRIPT_DIR/lib/host-aws.sh"
source "$SCRIPT_DIR/lib/host-install.sh"
source "$SCRIPT_DIR/lib/host-sync-config.sh"
source "$SCRIPT_DIR/lib/host-status.sh"
source "$SCRIPT_DIR/lib/host-service.sh"
source "$SCRIPT_DIR/lib/web-conf.sh"
source "$SCRIPT_DIR/lib/host-web.sh"

HOST_CONF="$SCRIPT_DIR/catalog-host.conf"
BUILD_CONF="$SCRIPT_DIR/cat-ctl.conf"
API_CONF="$SCRIPT_DIR/api.conf"
DB_CONF="$SCRIPT_DIR/database.conf"
CONF_NAME="$(basename "$HOST_CONF")"
DEFAULT_ENV=""; REMOTE_TMP_PREFIX=""; PROFILE_FILE=""; PROFILE_DIR_MODE=""; PROFILE_FILE_MODE=""; SERVICE_USER=""; SERVICE_GROUP=""
INSTALLED_CONFIG=""; INSTALLED_CONFIG_MODE=""; SSH_OPTIONS=""; SSH_CONNECT_TIMEOUT_SECONDS=""; SYNC_WAIT_SECONDS=""; SYNC_FAIL_LOG_LINES=""; PREREQ_COMMANDS=""
INSTALLER=""; CTL=""; DATABASE=0; CMD_ARG=""; LINES_ARG=""; FOLLOW=0; SERVER_PACKAGE_NAME=""; STATE_DIR=""; PUBLIC_KEY_STATE=""
AWS_CLI_URL=""; AWS_CLI_MIN_VERSION=""; AWS_CLI_KEY_FINGERPRINT=""; AWS_CLI_KEY_FILE=""; AWS_CLI_TOOLS=""; AWS_CLI_TOOL_PACKAGES=""; AWS_CLI_DOWNLOAD_SECONDS=""
WEB_TEST_ENVS=""; HOST_TOKEN_TTL_SECONDS=""; WEB_LOG_LINES=""; PROBE_TIMEOUT_SECONDS=""; AWS_CREDENTIALS_URL=""; SERVER_USER=""; SERVER_UNIT=""; ENV_FILE=""; NEW_TOKEN=0
CATALOG_REPO=""; PACKAGE_NAME=""; DEB_DIR=""; UNIT=""; TIMER=""; SYNC_CONFIG=""
MISSING=0; FAILED=0
HOST_ROWS=(); PROFILE_ROWS=(); ROBOT_ROWS=(); NOTES_ROWS=()
ENV_NAME=""; H_ALIAS=""; H_TRANSPORT=""; H_USER=""; H_REGION=""
PROFILE_NAMES=(); PROFILE_ARNS=()

SETTING_KEYS=(DEFAULT_ENV REMOTE_TMP_PREFIX PROFILE_FILE PROFILE_DIR_MODE PROFILE_FILE_MODE SERVICE_USER SERVICE_GROUP
  INSTALLED_CONFIG INSTALLED_CONFIG_MODE SSH_OPTIONS SSH_CONNECT_TIMEOUT_SECONDS SYNC_WAIT_SECONDS SYNC_FAIL_LOG_LINES PREREQ_COMMANDS
  INSTALLER CTL AWS_CLI_URL AWS_CLI_MIN_VERSION AWS_CLI_KEY_FINGERPRINT AWS_CLI_KEY_FILE AWS_CLI_TOOLS AWS_CLI_TOOL_PACKAGES AWS_CLI_DOWNLOAD_SECONDS
  WEB_TEST_ENVS HOST_TOKEN_TTL_SECONDS WEB_LOG_LINES PROBE_TIMEOUT_SECONDS AWS_CREDENTIALS_URL)
NUMBER_KEYS=(PROFILE_DIR_MODE PROFILE_FILE_MODE INSTALLED_CONFIG_MODE SSH_CONNECT_TIMEOUT_SECONDS SYNC_WAIT_SECONDS SYNC_FAIL_LOG_LINES AWS_CLI_DOWNLOAD_SECONDS
  HOST_TOKEN_TTL_SECONDS WEB_LOG_LINES PROBE_TIMEOUT_SECONDS)
KNOWN_TRANSPORT=ssh
COMMANDS="check aws-cli install config token start stop restart purge logs status"
EXIT_FAIL=1
EXIT_USAGE=2
EXIT_SSH=255
# Prints "<key> <bucket> <profile>" for every [robot_data.<key>] table of the sync config.
AWK_ROBOT_TABLES='/^\[robot_data\./ { gsub(/^\[robot_data\.|\]$/, ""); k = $0; next }
  /^\[/ { k = ""; next }
  k != "" && /^bucket/ { split($0, a, "\""); b[k] = a[2] }
  k != "" && /^aws_profile/ { split($0, a, "\""); p[k] = a[2] }
  END { for (k in b) print k, b[k], p[k] }'
AWK_NOTES_KEYS='/^\[/ { n = /^\[\[release_notes\]\]/; next } n && /^key/ { split($0, a, "\""); print a[2] }'

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--env NAME] check | aws-cli | install | config | status
       $(basename "$0") [--env NAME] token [--new]
       $(basename "$0") [--env NAME] start | stop | restart [server|https|sync|web|all]
       $(basename "$0") [--env NAME] purge [--database]
       $(basename "$0") [--env NAME] logs [server|https|sync|web|all] [--lines N] [--follow]
       $(basename "$0") -h | --help

Installs the catalog sync on one host and checks it, over $KNOWN_TRANSPORT. Settings, host rows and role ARNs are in $CONF_NAME.
Every step prints "already ..." when nothing changed and "created ..." when it did the work. Exit 0 on success, 1 on a failure
or a missing item, 2 on a wrong command or option.

  check     lists what the host is missing; changes nothing
  aws-cli   step 0: installs the AWS CLI v2 on the host after a signature check against a pinned key
  install   uploads both built packages and the token public key, installs them, writes the AWS profile file and the aws_profile lines of the host config, runs catalog-install;
            exit code is the installer's (11: no AWS profile gives credentials); in $WEB_TEST_ENVS also the HTTPS front, the web test app and its token
  config    writes the AWS profile file from the PROFILE rows, then checks that every profile gives credentials
  token     signs a token on this laptop (valid $HOST_TOKEN_TTL_SECONDS seconds) and sends it to the web test app; keeps a valid one, --new always signs
  start, stop, restart   act on server, https, sync, web (the web test app) or all (default all); the exit code of catalog-ctl is returned
  purge     removes the packages and keeps the data; --database removes the data too, and notes left by earlier web test apps
  logs      prints the last N journal lines (default 100) of the services through catalog-ctl; --follow keeps printing until Ctrl-C
  status    shows catalog-ctl status, version, config mode, the account and limits of the server, timer, bucket access, the result of one sync run and the web test app

  --env NAME   host to use (default $DEFAULT_ENV, the DEFAULT_ENV of $CONF_NAME)

Example: $(basename "$0") --env dev status
USAGE
}

is_setting() { local k; for k in "${SETTING_KEYS[@]}"; do [ "$k" = "$1" ] && return 0; done; return 1; }

load_conf() {
  local line key val k
  [ -f "$HOST_CONF" ] || { error "missing $HOST_CONF"; exit "$EXIT_FAIL"; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      HOST) HOST_ROWS+=("$val") ;;
      PROFILE) PROFILE_ROWS+=("$val") ;;
      ROBOT_DATA) ROBOT_ROWS+=("$val") ;;
      RELEASE_NOTES) NOTES_ROWS+=("$val") ;;
      *) is_setting "$key" || { error "$CONF_NAME: unknown key $key"; exit "$EXIT_FAIL"; }; printf -v "$key" '%s' "$val" ;;
    esac
  done <"$HOST_CONF"
  for k in "${SETTING_KEYS[@]}"; do [ -n "${!k}" ] || { error "$CONF_NAME: $k is missing"; exit "$EXIT_FAIL"; }; done
  for k in "${NUMBER_KEYS[@]}"; do [[ "${!k}" =~ ^[0-9]+$ ]] || { error "$CONF_NAME: $k must be a whole number"; exit "$EXIT_FAIL"; }; done
  check_rows
  load_web_conf
  read_keys "$BUILD_CONF" CATALOG_REPO PACKAGE_NAME SERVER_PACKAGE_NAME DEB_DIR DPKG_LOCK_WAIT_SECONDS DPKG_LOCK_POLL_SECONDS UNIT TIMER SYNC_CONFIG
  read_keys "$API_CONF" STATE_DIR PUBLIC_KEY_STATE SERVER_USER SERVER_UNIT
  read_keys "$DB_CONF" SECRETS_FILE ENV_FILE
}

read_keys() { # $1 = file, rest = keys wanted; sets those variables, a leading $HOME is expanded
  local file="$1" line key val k want
  shift
  [ -f "$file" ] || { error "missing $file"; exit "$EXIT_FAIL"; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    for want in "$@"; do [ "$want" = "$key" ] && printf -v "$key" '%s' "${val/#\$HOME/$HOME}"; done
  done <"$file"
  for k in "$@"; do [ -n "${!k}" ] || { error "$(basename "$file"): $k is missing"; exit "$EXIT_FAIL"; }; done
}

check_rows() {
  local row bars
  for row in ${HOST_ROWS[@]+"${HOST_ROWS[@]}"}; do
    bars="${row//[^|]/}"
    [ "${#bars}" -eq 4 ] && [ -n "${row%%|*}" ] || { error "$CONF_NAME: HOST row needs 5 fields and an env name: $row"; exit "$EXIT_FAIL"; }
  done
  for row in ${PROFILE_ROWS[@]+"${PROFILE_ROWS[@]}"}; do
    bars="${row//[^|]/}"
    [ "${#bars}" -eq 2 ] && [ -n "${row%%|*}" ] && [ -n "$(cut -d'|' -f2 <<<"$row")" ] || { error "$CONF_NAME: PROFILE row needs 3 fields, an env name and a profile name: $row"; exit "$EXIT_FAIL"; }
  done
}

select_env() { # sets H_* and PROFILE_* for ENV_NAME, or exits 2 when no HOST row has that name
  local row e a t u r found=0 n arn
  for row in ${HOST_ROWS[@]+"${HOST_ROWS[@]}"}; do
    IFS='|' read -r e a t u r <<<"$row"
    [ "$e" = "$ENV_NAME" ] || continue
    H_ALIAS="$a"; H_TRANSPORT="$t"; H_USER="$u"; H_REGION="$r"; found=1
  done
  [ "$found" -eq 1 ] || { error "unknown env $ENV_NAME: no HOST row in $CONF_NAME"; exit "$EXIT_USAGE"; }
  PROFILE_NAMES=(); PROFILE_ARNS=()
  for row in ${PROFILE_ROWS[@]+"${PROFILE_ROWS[@]}"}; do
    IFS='|' read -r e n arn <<<"$row"
    [ "$e" = "$ENV_NAME" ] || continue
    PROFILE_NAMES+=("$n"); PROFILE_ARNS+=("$arn")
  done
}

validate_host() { # $1 = command; every value the host contact needs
  local cmd="$1"
  [ -n "$H_ALIAS" ] || { error "$cmd: HOST $ENV_NAME has no ssh alias in $CONF_NAME"; return 1; }
  [ -n "$H_TRANSPORT" ] || { error "$cmd: HOST $ENV_NAME has no transport in $CONF_NAME"; return 1; }
  [ "$H_TRANSPORT" = "$KNOWN_TRANSPORT" ] || { error "$cmd: transport $H_TRANSPORT is not built"; return 1; }
  [ -n "$H_USER" ] || { error "$cmd: HOST $ENV_NAME has no ssh user in $CONF_NAME"; return 1; }
  [ -n "$H_REGION" ] || { error "$cmd: HOST $ENV_NAME has no AWS region in $CONF_NAME"; return 1; }
}

validate_profiles() { # $1 = command; one role ARN per profile of the selected env
  local cmd="$1" i
  [ "${#PROFILE_NAMES[@]}" -gt 0 ] || { error "$cmd: no PROFILE rows for $ENV_NAME in $CONF_NAME"; return 1; }
  for i in "${!PROFILE_NAMES[@]}"; do
    [ -n "${PROFILE_ARNS[$i]}" ] || { error "$cmd: PROFILE $ENV_NAME/${PROFILE_NAMES[$i]} has no role ARN in $CONF_NAME"; return 1; }
  done
}

host_transport() { # run CMD... | put LOCAL REMOTE; standard input reaches the remote command
  local mode="${1:-}" opts
  shift
  read -r -a opts <<<"$SSH_OPTIONS"
  opts+=(-o "ConnectTimeout=$SSH_CONNECT_TIMEOUT_SECONDS")
  case "$mode" in
    run) ssh "${opts[@]}" "$H_USER@$H_ALIAS" "$@" ;;
    put) scp -q "${opts[@]}" "$1" "$H_USER@$H_ALIAS:$2" ;;
    *) error "host_transport: unknown mode $mode"; return "$EXIT_USAGE" ;;
  esac
}

rq() { host_transport run "$(printf '%q ' "$@")" </dev/null; } # one command on the host, every word quoted for the remote shell; ssh must not read the caller's input
rq_ok() { rq "$@" >/dev/null 2>&1; }

item_ok() { log "ok $*"; }
item_missing() { warn "missing $*"; MISSING=1; }
item_fail() { error "fail $*"; FAILED=1; }

reachable() { # $1 = command; stops the command when ssh itself fails
  local rc=0
  rq true >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne "$EXIT_SSH" ] || { error "$1: cannot reach $H_ALIAS over $H_TRANSPORT as $H_USER"; return 1; }
}

local_deb() { ls -t "$CATALOG_REPO/$DEB_DIR/$1"_*.deb 2>/dev/null | head -1; } # newest built file of package $1, empty when there is none

robot_tables() { rq sudo -n awk "$AWK_ROBOT_TABLES" "$INSTALLED_CONFIG" 2>/dev/null | sort; }
notes_keys() { rq sudo -n awk "$AWK_NOTES_KEYS" "$INSTALLED_CONFIG" 2>/dev/null; }

cmd_check() {
  local c p args=(--check)
  ! web_enabled || args+=(--https-localhost)
  reachable check || return "$EXIT_FAIL"
  if rq_ok sudo -n true; then item_ok "passwordless sudo for $H_USER"; else item_missing "passwordless sudo for $H_USER"; fi
  for c in $PREREQ_COMMANDS; do
    if rq_ok command -v "$c"; then item_ok "prerequisite $c"; else item_missing "prerequisite $c"; fi
  done
  for p in "$PACKAGE_NAME" "$SERVER_PACKAGE_NAME"; do
    if [ -n "$(local_deb "$p")" ]; then item_ok "local package file $p"
    else item_missing "local package file $p (build it with: ./cat-ctl.sh build --deb)"; fi
  done
  if rq_ok sudo -n test -f "$PROFILE_FILE"; then item_ok "profile file $PROFILE_FILE"; else item_missing "profile file $PROFILE_FILE"; fi
  if rq_ok sudo -n test -x "$INSTALLER"; then rq sudo -n "$INSTALLER" "${args[@]}" || MISSING=1
  else item_missing "installer $INSTALLER (run install first)"; fi
  ! web_enabled || check_web
  [ "$MISSING" -eq 0 ]
}

run_command() { # $1 = command; validates the conf for it, then runs it
  local cmd="$1"
  validate_host "$cmd" || return "$EXIT_FAIL"
  case "$cmd" in config|install) validate_profiles "$cmd" || return "$EXIT_FAIL" ;; esac
  case "$cmd" in
    check) cmd_check ;;
    aws-cli) cmd_aws_cli ;;
    install) cmd_install ;;
    config) cmd_config ;;
    token) cmd_token ;;
    start|stop|restart) cmd_service "$cmd" ;;
    purge) cmd_purge ;;
    logs) cmd_logs ;;
    status) cmd_status ;;
    *) error "$cmd: not built yet"; return "$EXIT_FAIL" ;;
  esac
}

main() {
  local cmd="" env_given=""
  load_conf
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --env) [ "$#" -ge 2 ] || { error "--env needs a name"; exit "$EXIT_USAGE"; }; env_given="$2"; shift 2 ;;
      --database) DATABASE=1; shift ;;
      --follow) FOLLOW=1; shift ;;
      --new) NEW_TOKEN=1; shift ;;
      --lines) [ "$#" -ge 2 ] || { error "--lines needs a number"; exit "$EXIT_USAGE"; }; LINES_ARG="$2"; shift 2 ;;
      -*) error "unknown option: $1"; exit "$EXIT_USAGE" ;;
      *) if [ -z "$cmd" ]; then cmd="$1"
         elif [ -z "$CMD_ARG" ] && is_service_command "$cmd"; then CMD_ARG="$1"
         else error "one command only: $cmd and $1 were given"; exit "$EXIT_USAGE"; fi
         shift ;;
    esac
  done
  [ "$DATABASE" -eq 0 ] || [ "$cmd" = purge ] || { error "--database is only for purge"; exit "$EXIT_USAGE"; }
  [ -z "$LINES_ARG$([ "$FOLLOW" -eq 1 ] && echo f)" ] || [ "$cmd" = logs ] || { error "--lines and --follow are only for logs"; exit "$EXIT_USAGE"; }
  [ "$NEW_TOKEN" -eq 0 ] || [ "$cmd" = token ] || { error "--new is only for token"; exit "$EXIT_USAGE"; }
  [ -n "$cmd" ] || { error "a command is needed: $COMMANDS (--help)"; exit "$EXIT_USAGE"; }
  case " $COMMANDS " in *" $cmd "*) ;; *) error "unknown command: $cmd"; exit "$EXIT_USAGE" ;; esac
  ENV_NAME="${env_given:-$DEFAULT_ENV}"
  select_env
  run_command "$cmd"
  exit $?
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi

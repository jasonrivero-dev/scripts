#!/usr/bin/env bash
# Installs and checks the catalog sync on one host over ssh; every contact with the host goes through host_transport.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"

HOST_CONF="$SCRIPT_DIR/catalog-host.conf"
BUILD_CONF="$SCRIPT_DIR/cat-ctl.conf"
DB_CONF="$SCRIPT_DIR/database.conf"
CONF_NAME="$(basename "$HOST_CONF")"
DEFAULT_ENV=""; REMOTE_TMP_PREFIX=""; PROFILE_FILE=""; PROFILE_DIR_MODE=""; PROFILE_FILE_MODE=""; SERVICE_USER=""; SERVICE_GROUP=""
INSTALLED_CONFIG=""; INSTALLED_CONFIG_MODE=""; SSH_OPTIONS=""; SSH_CONNECT_TIMEOUT_SECONDS=""; SYNC_WAIT_SECONDS=""; PREREQ_COMMANDS=""
CATALOG_REPO=""; PACKAGE_NAME=""; DEB_DIR=""; UNIT=""; TIMER=""; ENV_FILE=""; DB_NAME=""
MISSING=0; FAILED=0
HOST_ROWS=(); PROFILE_ROWS=()
ENV_NAME=""; H_ALIAS=""; H_TRANSPORT=""; H_USER=""; H_REGION=""
PROFILE_NAMES=(); PROFILE_ARNS=()

SETTING_KEYS=(DEFAULT_ENV REMOTE_TMP_PREFIX PROFILE_FILE PROFILE_DIR_MODE PROFILE_FILE_MODE SERVICE_USER SERVICE_GROUP
  INSTALLED_CONFIG INSTALLED_CONFIG_MODE SSH_OPTIONS SSH_CONNECT_TIMEOUT_SECONDS SYNC_WAIT_SECONDS PREREQ_COMMANDS)
NUMBER_KEYS=(PROFILE_DIR_MODE PROFILE_FILE_MODE INSTALLED_CONFIG_MODE SSH_CONNECT_TIMEOUT_SECONDS SYNC_WAIT_SECONDS)
KNOWN_TRANSPORT=ssh
COMMANDS="check install config status"
EXIT_FAIL=1
EXIT_USAGE=2
EXIT_SSH=255
# Prints "<key> <bucket> <profile>" for every [robot_data.<key>] table of the sync config.
AWK_ROBOT_TABLES='/^\[robot_data\./ { gsub(/^\[robot_data\.|\]$/, ""); k = $0; next }
  /^\[/ { k = ""; next }
  k != "" && /^bucket/ { split($0, a, "\""); b[k] = a[2] }
  k != "" && /^aws_profile/ { split($0, a, "\""); p[k] = a[2] }
  END { for (k in b) print k, b[k], p[k] }'

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--env NAME] check | install | config | status
       $(basename "$0") -h | --help

Installs the catalog sync on one host and checks it, over $KNOWN_TRANSPORT. Settings, host rows and role ARNs are in $CONF_NAME.
Every step prints "already ..." when nothing changed and "created ..." when it did the work. Exit 0 on success, 1 on a failure
or a missing item, 2 on a wrong command or option.

  check     lists what the host is missing; changes nothing
  install   uploads the built package, installs it, sets up the database, enables the timer
  config    writes the AWS profile file from the PROFILE rows
  status    shows version, config mode, timer, bucket access and the result of one sync run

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
      *) is_setting "$key" || { error "$CONF_NAME: unknown key $key"; exit "$EXIT_FAIL"; }; printf -v "$key" '%s' "$val" ;;
    esac
  done <"$HOST_CONF"
  for k in "${SETTING_KEYS[@]}"; do [ -n "${!k}" ] || { error "$CONF_NAME: $k is missing"; exit "$EXIT_FAIL"; }; done
  for k in "${NUMBER_KEYS[@]}"; do [[ "${!k}" =~ ^[0-9]+$ ]] || { error "$CONF_NAME: $k must be a whole number"; exit "$EXIT_FAIL"; }; done
  check_rows
  read_keys "$BUILD_CONF" CATALOG_REPO PACKAGE_NAME DEB_DIR UNIT TIMER
  read_keys "$DB_CONF" ENV_FILE DB_NAME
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

host_version() { rq dpkg-query -W -f='${Version}' "$PACKAGE_NAME" 2>/dev/null; }

local_deb_version() { # version of the newest built package on the laptop, empty when there is none
  local deb
  deb="$(ls -t "$CATALOG_REPO/$DEB_DIR"/*.deb 2>/dev/null | head -1)"
  [ -n "$deb" ] || return 0
  dpkg-deb -f "$deb" Version 2>/dev/null
}

robot_tables() { rq sudo -n awk "$AWK_ROBOT_TABLES" "$INSTALLED_CONFIG" 2>/dev/null | sort; }

cmd_check() {
  local c have
  reachable check || return "$EXIT_FAIL"
  if rq_ok sudo -n true; then item_ok "passwordless sudo for $H_USER"; else item_missing "passwordless sudo for $H_USER"; fi
  for c in $PREREQ_COMMANDS; do
    if rq_ok command -v "$c"; then item_ok "prerequisite $c"; else item_missing "prerequisite $c"; fi
  done
  have="$(host_version)"
  if [ -n "$have" ]; then item_ok "package $PACKAGE_NAME $have"; else item_missing "package $PACKAGE_NAME"; fi
  if [ "$(rq sudo -n -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='$DB_NAME'" 2>/dev/null)" = 1 ]; then
    item_ok "database $DB_NAME"; else item_missing "database $DB_NAME"; fi
  if rq_ok sudo -n test -f "$ENV_FILE"; then item_ok "env file $ENV_FILE"; else item_missing "env file $ENV_FILE"; fi
  if rq_ok sudo -n test -f "$PROFILE_FILE"; then item_ok "profile file $PROFILE_FILE"; else item_missing "profile file $PROFILE_FILE"; fi
  if rq_ok systemctl is-enabled "$TIMER" && rq_ok systemctl is-active "$TIMER"; then item_ok "timer $TIMER enabled and active"
  else item_missing "timer $TIMER enabled and active"; fi
  [ "$MISSING" -eq 0 ]
}

status_package() {
  local have want
  have="$(host_version)"; want="$(local_deb_version)"
  if [ -z "$have" ]; then item_fail "package $PACKAGE_NAME is not installed"; return; fi
  if [ -z "$want" ]; then warn "no local .deb to compare"; item_ok "package $PACKAGE_NAME $have"; return; fi
  if [ "$have" = "$want" ]; then item_ok "package $PACKAGE_NAME $have equals the local .deb"
  else item_fail "package $PACKAGE_NAME $have, local .deb $want"; fi
}

status_config() {
  local got want="$INSTALLED_CONFIG_MODE root:$SERVICE_GROUP"
  got="$(rq sudo -n stat -c '%a %U:%G' "$INSTALLED_CONFIG" 2>/dev/null)"
  if [ "$got" = "$want" ]; then item_ok "config $INSTALLED_CONFIG is $got"; else item_fail "config $INSTALLED_CONFIG is '${got:-missing}', expected $want"; fi
}

status_buckets() { # one line per robot_data bucket: can the service user list it with its profile
  local key bucket profile
  while read -r key bucket profile; do
    [ -n "$key" ] || continue
    if rq_ok sudo -n -u "$SERVICE_USER" env "AWS_CONFIG_FILE=$PROFILE_FILE" aws s3api list-objects-v2 --bucket "$bucket" --max-items 1 \
         --profile "$profile" --region "$H_REGION"; then item_ok "bucket $key ($bucket) readable with profile $profile"
    else item_fail "bucket $key ($bucket) not readable with profile $profile"; fi
  done <<<"$TABLES"
}

status_timer() {
  if rq_ok systemctl is-enabled "$TIMER" && rq_ok systemctl is-active "$TIMER"; then item_ok "timer $TIMER enabled and active"
  else item_fail "timer $TIMER is not enabled and active"; fi
}

status_sync() { # one sync run; the journal of the run holds one robot data line per bucket
  local out exit_line key bucket profile line failed
  out="$(printf '%s\n' "start=\$(date '+%Y-%m-%d %H:%M:%S')" \
    "timeout $SYNC_WAIT_SECONDS sudo -n systemctl start --wait $UNIT; rc=\$?" \
    "sudo -n journalctl -u $UNIT --since \"\$start\" -o cat --no-pager" 'echo "SYNC_EXIT=$rc"' | host_transport run bash -s 2>/dev/null)"
  exit_line="$(grep '^SYNC_EXIT=' <<<"$out" | tail -1)"
  if [ "$exit_line" = "SYNC_EXIT=0" ]; then item_ok "sync run exited 0"; else item_fail "sync run exited ${exit_line#SYNC_EXIT=}"; fi
  while read -r key bucket profile; do
    [ -n "$key" ] || continue
    line="$(grep -F "robot data '$key':" <<<"$out" | tail -1)"
    if [ -z "$line" ]; then item_fail "sync run has no robot data line for $key"; continue; fi
    failed="$(sed -n -E 's/.*[^0-9]([0-9]+) failed.*/\1/p' <<<"$line")"
    if [ "$failed" = 0 ]; then item_ok "robot data '$key' reported, 0 failed"; else item_fail "robot data '$key': ${failed:-unreadable} failed"; fi
  done <<<"$TABLES"
}

cmd_status() {
  reachable status || return "$EXIT_FAIL"
  TABLES="$(robot_tables)"
  status_package
  status_config
  [ -n "$TABLES" ] || item_fail "no [robot_data.*] tables in $INSTALLED_CONFIG"
  status_buckets
  status_timer
  status_sync
  [ "$FAILED" -eq 0 ]
}

run_command() { # $1 = command; validates the conf for it, then runs it
  local cmd="$1"
  validate_host "$cmd" || return "$EXIT_FAIL"
  [ "$cmd" != config ] || validate_profiles "$cmd" || return "$EXIT_FAIL"
  case "$cmd" in
    check) cmd_check ;;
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
      -*) error "unknown option: $1"; exit "$EXIT_USAGE" ;;
      *) [ -z "$cmd" ] || { error "one command only: $cmd and $1 were given"; exit "$EXIT_USAGE"; }; cmd="$1"; shift ;;
    esac
  done
  [ -n "$cmd" ] || { error "a command is needed: $COMMANDS (--help)"; exit "$EXIT_USAGE"; }
  case " $COMMANDS " in *" $cmd "*) ;; *) error "unknown command: $cmd"; exit "$EXIT_USAGE" ;; esac
  ENV_NAME="${env_given:-$DEFAULT_ENV}"
  select_env
  run_command "$cmd"
  exit $?
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi

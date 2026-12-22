#!/usr/bin/env bash
# Starts the read API, reads the synthetic robot through POST /robots/batch, then removes the robot and stops the server.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"
source "$SCRIPT_DIR/api-lib.sh"

SEED_CONF="$SCRIPT_DIR/robot-seed.conf"
SEED_BUCKET=""; SEED_ROBOT_ID=""
SERVER_PID=""; SERVER_LOG=""; REPLY=""; USING_UNIT=0

usage() {
  cat <<USAGE
Usage: $(basename "$0")
       $(basename "$0") -h | --help

End-to-end check of the catalog read API on this machine, each step idempotent:
  1 api-keys.sh, api-install.sh, api-setup.sh, api-token.sh (each prints "already ..." or "created")
  2 the packaged service SERVER_UNIT, when it is active, is restarted (so it runs the installed binary) and left running; otherwise
    api-run.sh starts in the background and is stopped at the end. Waits up to E2E_SERVER_WAIT_SECONDS of $(basename "$API_CONF") for API_BIND
  3 robot-seed.sh seed: the synthetic robot of $(basename "$SEED_CONF")
  4 api-client.sh robots BUCKET:ROBOT_ID: needs HTTP 200, that robot in found, and a bundle of it that is in the catalog
  5 robot-seed.sh remove, and the server stopped when this script started it, also when a step failed

Needs the migrations applied (cat-ctl.sh migrate), the read-only role (setup-api-role.sh) and a built server (cat-ctl.sh build).
It asks for your sudo password when no sudo session is open. Exit 0 when every check passed, 1 otherwise.
USAGE
}

cleanup() {
  [ "$USING_UNIT" -eq 0 ] || log "server: $SERVER_UNIT left running"
  [ -z "$SERVER_PID" ] || { kill -TERM -- "-$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; log "server: stopped"; SERVER_PID=""; }
  "$SCRIPT_DIR/robot-seed.sh" remove || warn "the synthetic robot may still be there: run ./robot-seed.sh remove"
  [ -z "$SERVER_LOG" ] || rm -f "$SERVER_LOG"
  [ -z "$REPLY" ] || rm -f "$REPLY"
}

load_seed() {
  local line key val
  [ -f "$SEED_CONF" ] || { error "missing $SEED_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in SEED_BUCKET|SEED_ROBOT_ID) printf -v "$key" '%s' "$val" ;; esac
  done <"$SEED_CONF"
  [ -n "$SEED_BUCKET" ] && [ -n "$SEED_ROBOT_ID" ] || { error "SEED_BUCKET or SEED_ROBOT_ID is missing from $SEED_CONF"; exit 1; }
}

step() { # script args...: a failed step stops the run
  "$SCRIPT_DIR/$1" "${@:2}" || { error "step failed: $1 ${*:2}"; return 1; }
}

server_alive() {
  if [ "$USING_UNIT" -eq 1 ]; then systemctl is-active --quiet "$SERVER_UNIT"; else kill -0 "$SERVER_PID" 2>/dev/null; fi
}

server_log_tail() {
  if [ "$USING_UNIT" -eq 1 ]; then prv journalctl -u "$SERVER_UNIT" -n 20 --no-pager >&2; else tail -n 20 "$SERVER_LOG" >&2; fi
}

wait_for_server() {
  local host="${API_BIND%:*}" port="${API_BIND##*:}" waited=0
  while [ "$waited" -lt "$E2E_SERVER_WAIT_SECONDS" ]; do
    server_alive || { error "server: exited before it listened"; server_log_tail; return 1; }
    if (exec 3<>"/dev/tcp/$host/$port") 2>/dev/null; then log "server: listening on $API_BIND"; return 0; fi
    sleep "$E2E_SERVER_POLL_SECONDS"; waited=$((waited + E2E_SERVER_POLL_SECONDS))
  done
  error "server: nothing listening on $API_BIND after ${E2E_SERVER_WAIT_SECONDS}s"; server_log_tail; return 1
}

start_server() {
  if systemctl is-active --quiet "$SERVER_UNIT"; then
    USING_UNIT=1
    log "server: restarting $SERVER_UNIT"
    prv systemctl restart "$SERVER_UNIT" || { error "server: restart of $SERVER_UNIT failed"; return 1; }
    wait_for_server
    return
  fi
  if (exec 3<>"/dev/tcp/${API_BIND%:*}/${API_BIND##*:}") 2>/dev/null; then error "something already listens on $API_BIND: stop it first"; return 1; fi
  SERVER_LOG="$(umask 077; mktemp)" || { error "cannot create a temporary file"; return 1; }
  setsid "$SCRIPT_DIR/api-run.sh" >"$SERVER_LOG" 2>&1 </dev/null &
  SERVER_PID=$!
  wait_for_server
}

check_reply() { # the reply file: HTTP 200 line, then the JSON
  local json
  grep -q 'HTTP 200 POST /robots/batch' "$REPLY" || { error "robots: the reply is not HTTP 200"; cat "$REPLY" >&2; return 1; }
  json="$(sed -n '/^{/,$p' "$REPLY")"
  printf '%s' "$json" | jq -e --arg b "$SEED_BUCKET" --arg r "$SEED_ROBOT_ID" \
    '.found | any(.bucket == $b and .robot_id == $r)' >/dev/null || { error "robots: $SEED_BUCKET:$SEED_ROBOT_ID is not in found"; return 1; }
  printf '%s' "$json" | jq -e --arg b "$SEED_BUCKET" --arg r "$SEED_ROBOT_ID" \
    '.found[] | select(.bucket == $b and .robot_id == $r) | .bundles | any(.in_catalog and (.components | length) > 0)' >/dev/null \
    || { error "robots: the robot has no bundle that is in the catalog with components"; return 1; }
  log "robots: PASS HTTP 200, $SEED_BUCKET:$SEED_ROBOT_ID found with a bundle that is in the catalog"
}

main() {
  case "${1:-}" in -h|--help) load_api_conf; load_seed; usage; exit 0 ;; "") ;; *) error "unknown option: $1"; exit 2 ;; esac
  load_api_conf; load_seed
  command -v jq >/dev/null 2>&1 || { error "jq is missing: run ./install-prerequisites.sh"; exit 1; }
  trap cleanup EXIT
  step api-keys.sh && step api-install.sh && step api-setup.sh && step api-token.sh || exit 1
  start_server || exit 1
  step robot-seed.sh seed || exit 1
  REPLY="$(umask 077; mktemp)" || { error "cannot create a temporary file"; exit 1; }
  "$SCRIPT_DIR/api-client.sh" robots "$SEED_BUCKET:$SEED_ROBOT_ID" >"$REPLY" 2>&1 || { error "robots: the call failed"; cat "$REPLY" >&2; exit 1; }
  check_reply || exit 1
  log "api: passed"
}

main "$@"

#!/usr/bin/env bash
# Runs the catalog read API server in the foreground as the service user, with the installed config and env file.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"
source "$SCRIPT_DIR/api-lib.sh"

CHECK_ONLY=0; BINARY_OVERRIDE=""
LOAD_ENV='while IFS= read -r l || [ -n "$l" ]; do case "$l" in ""|"#"*) ;; [A-Za-z_]*=*) export "$l" ;; esac; done <"$1"; shift; exec "$@"'

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check] [--binary PATH]
       $(basename "$0") -h | --help

Starts the catalog server as SERVICE_USER (cat-ctl.conf) in the foreground; Ctrl-C stops it. It runs
  API_INSTALL_BINARY --config CONF_DIR/SERVER_CONF
with an empty environment plus HOME, PATH and the lines of CONF_DIR/SERVER_ENV, so the database URL reaches the server through
its environment only: it is never on a command line or on the screen. Nothing of the shell's environment is passed on.

Before it starts, it reports when the binary was built and warns when it is older than the checkout's sources or differs from the
build (./cat-ctl.sh install installs the build). It checks the binary, the service user, the config file, the public key and the env file, and says which command
makes what is missing. A server already answering on API_BIND is reported and not started a second time.

  --check          run the checks only; exit 1 when something is missing
  --binary PATH    server binary to run instead of API_INSTALL_BINARY
USAGE
}

binary_report() { # age of the binary; warnings when the build or its sources are newer than the installed copy
  local built="$CATALOG_REPO/$SERVER_BINARY" newer
  log "binary: $1, $(binary_age "$1")"
  [ "$1" = "$API_INSTALL_BINARY" ] && [ -x "$built" ] || return 0
  [ "$(binary_sha "$1")" = "$(binary_sha "$built")" ] || warn "binary: differs from the build ($built, $(binary_age "$built")): run ./cat-ctl.sh build --deb, then ./cat-ctl.sh install"
  newer="$(source_newer "$built")"
  [ -z "$newer" ] || warn "binary: the build is older than $newer: run ./cat-ctl.sh build --deb, then ./cat-ctl.sh install"
}

checks() { # prints one line per missing piece; returns 1 when any is missing
  local bin="$1" rc=0
  [ -x "$bin" ] || { error "binary: not installed ($bin): run ./cat-ctl.sh build --deb, then ./cat-ctl.sh install"; rc=1; }
  if getent passwd "$SERVICE_USER" >/dev/null 2>&1; then
    [ ! -x "$bin" ] || as_service test -x "$bin" || { error "binary: $SERVICE_USER cannot execute $bin (a directory on its path is not readable by $SERVICE_USER): run ./cat-ctl.sh install"; rc=1; }
  else error "user $SERVICE_USER: missing (the package creates it)"; rc=1; fi
  [ ! -x "$bin" ] || binary_report "$bin"
  prv_test -f "$CONF_DIR/$SERVER_CONF" || { error "config: missing ($CONF_DIR/$SERVER_CONF): run ./local-install.sh"; rc=1; }
  prv_test -f "$CONF_DIR/$PUBLIC_KEY_INSTALLED" || { error "public key: missing ($CONF_DIR/$PUBLIC_KEY_INSTALLED): run ./api-keys.sh and ./local-install.sh"; rc=1; }
  if prv_test -f "$CONF_DIR/$SERVER_ENV"; then
    grep -q "^$SERVER_ENV_KEY=." <<<"$(prv_read "$CONF_DIR/$SERVER_ENV")" || { error "env file: $SERVER_ENV_KEY not set ($CONF_DIR/$SERVER_ENV): run ./local-install.sh"; rc=1; }
  else error "env file: missing ($CONF_DIR/$SERVER_ENV): run ./local-install.sh"; rc=1; fi
  return $rc
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) load_api_conf; usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      --binary) [ "$#" -ge 2 ] || { error "--binary needs a path"; exit 2; }; BINARY_OVERRIDE="$2"; shift 2 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  load_api_conf
  load_build_conf
  local bin="${BINARY_OVERRIDE:-$API_INSTALL_BINARY}"
  checks "$bin" || exit 1
  log "checks: binary, user, config, public key and env file are in place"
  [ "$CHECK_ONLY" -eq 0 ] || exit 0
  if (exec 3<>"/dev/tcp/${API_BIND%:*}/${API_BIND##*:}") 2>/dev/null; then error "something already listens on $API_BIND: stop it first (the server is not started twice)"; exit 1; fi
  command -v sudo >/dev/null 2>&1 || [ "$(id -u)" -eq 0 ] || { error "sudo is needed to run as $SERVICE_USER"; exit 1; }
  log "run: as $SERVICE_USER: $bin --config $CONF_DIR/$SERVER_CONF (listening on $API_BIND; Ctrl-C stops it)"
  as_service env -i HOME="$NOVARC_HOME" PATH="$RUN_PATH" bash -c "$LOAD_ENV" _ "$CONF_DIR/$SERVER_ENV" "$bin" --config "$CONF_DIR/$SERVER_CONF"
  local rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 130 ] || [ "$rc" -eq 143 ] && log "run: stopped" || error "run: the server exited with $rc"
  exit "$rc"
}

main "$@"

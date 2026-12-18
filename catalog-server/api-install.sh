#!/usr/bin/env bash
# Copies the built catalog server binary to API_INSTALL_BINARY, where the service user can execute it.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"
source "$SCRIPT_DIR/api-lib.sh"

CHECK_ONLY=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check]
       $(basename "$0") -h | --help

Installs the server binary built in the catalog-server checkout (cat-ctl.conf CATALOG_REPO, SERVER_BINARY of $(basename "$API_CONF")) as
API_INSTALL_BINARY (root:root, mode API_INSTALL_MODE) through sudo, because the checkout is not readable by SERVICE_USER. Run it after
every build of the server. Each step checks first and prints "already ..." or "created". Exits 1 when a step failed.

  1 built binary: exists; says when it was built and warns when a source file changed after it (build again)
  2 install: copied when the content differs from the installed copy (compared by SHA-256), then verified
  3 SERVICE_USER can execute the installed copy

  --check   change nothing; report whether the installed copy matches the build
USAGE
}

step_built() {
  local newer
  [ -x "$BUILT" ] || { error "[1/3] built binary: missing ($BUILT): run ./cat-ctl.sh build"; return 1; }
  log "[1/3] built binary: $BUILT, $(binary_age "$BUILT")"
  newer="$(source_newer "$BUILT")"
  [ -z "$newer" ] || warn "[1/3] built binary: older than $newer; run ./cat-ctl.sh build to include the change"
}

step_install() {
  local built installed
  built="$(binary_sha "$BUILT")"
  [ -r "$API_INSTALL_BINARY" ] || log "[2/3] install: reading $API_INSTALL_BINARY (sudo may ask for your password)"
  installed="$(prv_test -f "$API_INSTALL_BINARY" && prv sha256sum "$API_INSTALL_BINARY" 2>/dev/null | cut -d' ' -f1)"
  if [ -n "$installed" ] && [ "$installed" = "$built" ]; then log "[2/3] install: already $API_INSTALL_BINARY (same content as the build)"; return 0; fi
  [ "$CHECK_ONLY" -eq 0 ] || { warn "[2/3] install: $API_INSTALL_BINARY is $([ -n "$installed" ] && echo different from the build || echo missing or not readable without sudo); run $(basename "$0")"; return 1; }
  prv install -D -m "$API_INSTALL_MODE" -o root -g root "$BUILT" "$API_INSTALL_BINARY" || { error "[2/3] install: copy to $API_INSTALL_BINARY failed"; return 1; }
  [ "$(prv sha256sum "$API_INSTALL_BINARY" 2>/dev/null | cut -d' ' -f1)" = "$built" ] || { error "[2/3] install: $API_INSTALL_BINARY differs from the build after the copy"; return 1; }
  log "[2/3] install: created $API_INSTALL_BINARY (root:root mode $API_INSTALL_MODE)"
}

step_exec() {
  getent passwd "$SERVICE_USER" >/dev/null 2>&1 || { warn "[3/3] user $SERVICE_USER: missing (the package or setup-database.sh creates it)"; return 1; }
  as_service test -x "$API_INSTALL_BINARY" || { error "[3/3] $SERVICE_USER cannot execute $API_INSTALL_BINARY (a directory on its path is not readable by $SERVICE_USER)"; return 1; }
  log "[3/3] $SERVICE_USER can execute $API_INSTALL_BINARY"
}

main() {
  local rc=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) load_api_conf; usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  load_api_conf
  load_build_conf
  BUILT="$CATALOG_REPO/$SERVER_BINARY"
  step_built || exit 1
  step_install || rc=1
  [ "$rc" -eq 0 ] && { step_exec || rc=1; }
  exit "$rc"
}

main "$@"

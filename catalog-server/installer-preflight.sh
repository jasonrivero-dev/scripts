#!/usr/bin/env bash
# Checks that the installer end-to-end test can start: local files, the host, its system and sudo. Changes nothing.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/installer-e2e-common.sh"

e2e_usage() {
  cat <<USAGE
Usage: $(basename "$0") [--env NAME]
       $(basename "$0") -h | --help

Checks, one ok or missing line each, that installer-e2e.sh can start on the host of the environment (default: DEFAULT_ENV of
catalog-host.conf): the host answers over ssh, runs the system named in installer-e2e.conf and has passwordless sudo; both built packages, the token
key pair and the test token exist on this machine; every role ARN is filled in. Changes nothing. Exit 0 when nothing is missing, 1 otherwise.
USAGE
}

preflight_local() {
  local p key="$STATE_DIR/$PUBLIC_KEY_STATE"
  for p in "$PACKAGE_NAME" "$SERVER_PACKAGE_NAME"; do
    if [ -n "$(local_deb "$p")" ]; then item_ok "local package file $p"
    else item_missing "local package file $p (build it with: ./cat-ctl.sh build --deb)"; fi
  done
  if [ -s "$key" ] && ! grep -q 'PRIVATE KEY' "$key"; then item_ok "token public key $key"; else item_missing "token public key $key (create it with: ./api-keys.sh)"; fi
  if [ -s "$STATE_DIR/$PRIVATE_KEY" ]; then item_ok "token private key"; else item_missing "token private key $STATE_DIR/$PRIVATE_KEY (create it with: ./api-keys.sh)"; fi
  if [ -s "$STATE_DIR/$TOKEN_FILE" ]; then item_ok "test token"; else item_missing "test token $STATE_DIR/$TOKEN_FILE (create it with: ./api-token.sh)"; fi
  for p in openssl timeout; do
    if command -v "$p" >/dev/null 2>&1; then item_ok "local command $p"; else item_missing "local command $p"; fi
  done
  if validate_profiles installer-preflight; then item_ok "role ARNs of $ENV_NAME"; else MISSING=1; fi
}

preflight_host() {
  reachable installer-preflight || { MISSING=1; return 0; }
  if rq_ok sudo -n true; then item_ok "passwordless sudo for $H_USER"; else item_missing "passwordless sudo for $H_USER"; fi
  if rq_ok grep -qx "ID=$REQUIRED_OS_ID" /etc/os-release && rq_ok grep -qx "VERSION_ID=\"$REQUIRED_OS_VERSION\"" /etc/os-release; then
    item_ok "host system $REQUIRED_OS_ID $REQUIRED_OS_VERSION"
  else item_missing "host system $REQUIRED_OS_ID $REQUIRED_OS_VERSION"; fi
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) e2e_usage; exit 0 ;;
      --env) e2e_env_option "${2:-}"; shift 2 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  e2e_load || exit 1
  preflight_local
  preflight_host
  [ "$MISSING" -eq 0 ]
}

main "$@"

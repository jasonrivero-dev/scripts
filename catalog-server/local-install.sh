#!/usr/bin/env bash
# Runs the packaged installer (catalog-install) on this machine with the test public key; idempotent, the installer's exit code is returned.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check]
       $(basename "$0") -h | --help

Runs the installer that the server package carries (catalog-install, path INSTALLER of catalog-host.conf) on this machine as root, with
the public key made by api-keys.sh (STATE_DIR and PUBLIC_KEY_STATE of api.conf). It creates the database and the roles, applies the
migrations, installs the key, starts the server and puts it behind https://localhost (--https-localhost: installs Caddy when missing and
makes this machine and your browsers trust its certificate); each phase prints "already: ..." or "created: ...". Needs both packages installed
(./cat-ctl.sh install) and, until the installer checks AWS last, a service-user AWS login (./cat-ctl.sh aws, ./cat-ctl.sh config).
  --check   change nothing; the installer lists each phase as "already:" or "missing:"
Exit codes are the installer's: 0 done, 1 failed or missing, 2 refused input, 3 precondition, 11 no AWS profile gives credentials.
USAGE
}

main() {
  local check=() installer key
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --check) check=(--check); shift ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  load_conf
  installer="$(host_conf_value INSTALLER)" || exit 1
  key="$STATE_DIR/$PUBLIC_KEY_STATE"
  [ -x "$installer" ] || { error "$installer is missing: install the packages first (./cat-ctl.sh install)"; exit 1; }
  [ -s "$key" ] || { error "token public key $key is missing or empty: run ./api-keys.sh"; exit 1; }
  ! grep -q 'PRIVATE KEY' "$key" || { error "$key holds a private key; only the public key goes to the installer"; exit 1; }
  need_sudo || exit 1
  "${SUDO[@]}" "$installer" --token-public-key "$key" --https-localhost ${check[@]+"${check[@]}"}
}

main "$@"

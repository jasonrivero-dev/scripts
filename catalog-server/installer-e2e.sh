#!/usr/bin/env bash
# Runs the packaged catalog installer through its cases on the catalog host over ssh, then removes everything it installed.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/installer-e2e-common.sh"
source "$SCRIPT_DIR/lib/installer-e2e-steps.sh"

WORK_LOCAL=""; WORK_HOST=""

e2e_usage() {
  cat <<USAGE
Usage: $(basename "$0") [--env NAME]
       $(basename "$0") -h | --help

Runs installer-preflight.sh, then on the host of the environment (default: DEFAULT_ENV of catalog-host.conf, only the ones in
ALLOWED_ENVS of installer-e2e.conf) the cases of the packaged installer, one check each, and stops at the first one that fails:
  clean start (purge --database)        install of both packages without the installer
  refused calls (no key, private key, empty key, --drop-data without --yes, --check with --reset-passwords, no profile with AWS credentials)
  first install: read API answers 401 without a token and 200 with the test token; --check clean
  second install: nothing created, server not restarted
  one profile without AWS credentials: a warning names it, the install completes
  --reset-passwords; a different token key replaces the first and the first token is refused
  stop, start and restart of server, sync and all; logs of each target and --follow
  purge --database and purge: data and both packages gone

It wipes the catalog data on that host and leaves it without the catalog. Run it again at any time: it starts with a purge.
Needs the role ARNs of catalog-host.conf and the built packages. Prints "passed N" and exits 0 when every case passed, 1 otherwise.
USAGE
}

cleanup() {
  [ -z "$WORK_LOCAL" ] || rm -rf "$WORK_LOCAL"
  [ -z "$WORK_HOST" ] || rq rm -rf "$WORK_HOST" >/dev/null 2>&1
  [ "${DONE:-0}" -eq 1 ] || error "stopped after $PASSED passed checks; the host may hold a partial install: run the test again, it starts with a purge"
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
  "$SCRIPT_DIR/installer-preflight.sh" ${E2E_ENV_ARG:+--env "$E2E_ENV_ARG"} || { error "preflight failed: nothing was changed"; exit 1; }
  install_inputs || exit 1
  WORK_LOCAL="$(mktemp -d -t "$WORK_PREFIX.XXXXXX")" || exit 1
  trap cleanup EXIT
  WORK_HOST="$(rq mktemp -d -t "$WORK_PREFIX.XXXXXX")" || { error "cannot create a work directory on the host"; exit 1; }
  step_clean; step_debs_only; step_refusals; step_install; step_again; step_bad_profile; step_passwords; step_key_swap; step_control; step_logs; step_remove
  DONE=1
  log "passed $PASSED"
}

main "$@"

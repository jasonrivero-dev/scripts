#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] || [ $# -eq 0 ]; then
  cat <<USAGE
Usage: cloud-local.sh start|status|stop|restart|preflight --env dev|test|prod [--swr-app] [--preview]

Runs this checkout's NovApi and NovApp against the existing dev, test or
prod Postgres and OpenSearch tunnels. Both forwards and the OpenSearch
hosts mapping must already be in place. This command never opens or closes
tunnels, changes application checkouts, runs migrations, or writes/deletes
cloud data - itself. Pointed at prod, NovApi's own normal write routes
(saving a preset, editing a config, etc.) still reach prod's real Aurora
the moment you click them in the UI - this command gives no code-level
guard against that. Treat it as strictly look-only: browse, don't save.

  start     verify cloud access and start local NovApi/NovApp
  status    show only cloud-local managed process state
  stop      stop only cloud-local managed processes
  restart   stop then start (both services down briefly); same cloud access
            and port checks as start, same rollback as stop - no partial
            state left if either half fails. No NovApi-only restart: both
            always stop together.
  preflight run the same checks start runs (secrets, /etc/hosts, AWS ARN,
            tunnel listeners, cloud-check.sh --via-hostname) and report
            pass/fail, without starting NovApi or NovApp - the single
            "is everything connected" command to run before start.

  --swr-app   starts NovApp (only) with VITE_IS_NOVAI=false instead of the
              default true - for testing NovApp's SWR-branded UI. NovApi
              still starts with IS_NOVAI=true (unchanged) - this only
              affects which brand NovApp renders, not which backend data
              it reads. Only takes effect on start/restart; if cloud-local
              is already running, stop it first or this flag has no effect.
  --preview   builds NovApp for production (tsc -b && vite build) and
              serves that build with vite preview, instead of the normal
              vite dev server - for ruling out dev-only behavior (for
              example React 18 StrictMode's double-invoke of effects,
              which does not happen in a production build) before
              treating something as a real bug. Same backend, same
              VITE_IS_NOVAI value (plain or via --swr-app), same port -
              only the frontend's build/serve mode changes. Slower to
              start than a dev start (runs a real build every time).
              Only takes effect on start/restart; if cloud-local is
              already running, stop it first or this flag has no effect.
USAGE
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/steps/cloud_local.sh"

ACTION="${1:-}"
shift || true
ENV_NAME=""
APP_IS_NOVAI="true"
APP_MODE="dev"
while [ $# -gt 0 ]; do
  case "$1" in
    --env)
      [ $# -ge 2 ] || { error "--env requires a value"; exit 2; }
      ENV_NAME="$2"
      shift 2
      ;;
    --swr-app)
      APP_IS_NOVAI="false"
      shift
      ;;
    --preview)
      APP_MODE="preview"
      shift
      ;;
    *)
      error "unknown argument: $1"
      exit 2
      ;;
  esac
done

if [ "$ENV_NAME" != "dev" ] && [ "$ENV_NAME" != "test" ] && [ "$ENV_NAME" != "prod" ]; then
  error "--env dev, --env test, or --env prod is required"
  exit 2
fi

case "$ACTION" in
  start) cloud_local_start "$ENV_NAME" "$APP_IS_NOVAI" "$APP_MODE" ;;
  status) cloud_local_status "$ENV_NAME" ;;
  stop) cloud_local_stop "$ENV_NAME" ;;
  restart) cloud_local_restart "$ENV_NAME" "$APP_IS_NOVAI" "$APP_MODE" ;;
  preflight) cloud_local_preflight "$ENV_NAME" ;;
  *)
    error "first argument must be start, status, stop, restart, or preflight"
    exit 2
    ;;
esac

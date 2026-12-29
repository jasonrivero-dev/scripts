#!/usr/bin/env bash
# Builds, installs, tests, starts, inspects and uninstalls the catalog on this machine, one idempotent subcommand at a time.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PROG_NAME="$(basename "$0")"
LIB_DIR="$SCRIPT_DIR/lib"

source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

# Functional libraries (sourced in dependency order)
source "$LIB_DIR/common.sh"
source "$LIB_DIR/access.sh"
source "$LIB_DIR/db.sh"
source "$LIB_DIR/sync-config.sh"
source "$LIB_DIR/aws.sh"
source "$LIB_DIR/dpkg-wait.sh"
source "$LIB_DIR/deb-content.sh"
source "$LIB_DIR/web-conf.sh"
source "$LIB_DIR/web-package.sh"
source "$LIB_DIR/package.sh"
source "$LIB_DIR/quality.sh"
source "$LIB_DIR/service.sh"
source "$LIB_DIR/data.sh"
source "$LIB_DIR/local-service.sh"

cmd_init() { # prerequisites, access, migrations and the AWS login; the database itself comes from local-install.sh
  need_repo || return 1
  "$SCRIPT_DIR/install-prerequisites.sh" || { error "install-prerequisites.sh failed"; return 1; }
  step_novarc_access || { error "novarc access check failed"; return 1; }
  step_migrations || return 1
  ensure_service_aws || { error "novarc AWS setup failed"; return 1; }
  log "init: done"
}

cmd_status() {
  need_repo || return 1
  local bin="$CATALOG_REPO/$SYNC_BINARY" pending p profiles state result
  if [ -x "$bin" ]; then log "binary: built ($bin)"; else warn "binary: not built (run build)"; fi
  if db_url >/dev/null; then
    if pending="$(migrations_pending)"; then
      [ "$pending" -eq 0 ] && log "database: reachable, migrations applied" || warn "database: reachable, $pending migration(s) pending (run init)"
    fi
  else warn "database: $ENV_KEY not set in $ENV_FILE (run init)"; fi
  if unit_installed "$UNIT"; then
    state="$(systemctl show "$UNIT" -p ActiveState --value 2>/dev/null)"; result="$(systemctl show "$UNIT" -p Result --value 2>/dev/null)"
    if [ "$state" = failed ] || { [ -n "$result" ] && [ "$result" != success ]; }; then
      warn "service: last run FAILED (state $state, result $result); see: $PROG_NAME logs"
    else log "service: $state (last result ${result:-none})"; fi
  else warn "service: not installed"; fi
  if unit_installed "$TIMER"; then
    local tenabled tactive last mono
    tenabled="$(systemctl is-enabled "$TIMER" 2>/dev/null)"; tactive="$(systemctl is-active "$TIMER" 2>/dev/null)"
    last="$(systemctl show "$TIMER" -p LastTriggerUSec --value 2>/dev/null)"
    mono="$(systemctl show "$TIMER" -p TimersMonotonic --value 2>/dev/null | grep -o 'OnUnitActiveUSec=[^ ;]*' | tail -1 | cut -d= -f2)"
    log "timer: ${tenabled:-unknown}, ${tactive:-unknown}; next: $(systemctl list-timers "$TIMER" --no-legend 2>/dev/null | awk '{print $1, $2, $3}'); last: ${last:-never}"
    [ "$tenabled" = enabled ] || warn "timer: $tenabled; the package enables it at install, reinstall the package to fix"
    if [ -f "$DROPIN_DIR/$DROPIN_FILE" ]; then log "timer: interval ${mono:-unknown} (development override active, $DROPIN_DIR/$DROPIN_FILE)"
    else log "timer: interval ${mono:-unknown} (packaged default)"; fi
  else warn "timer: not installed"; fi
  profiles="$(sync_profiles)" || { warn "aws: cannot read profiles from $SYNC_CONFIG"; return 0; }
  service_user_exists || { warn "aws: user $SERVICE_USER does not exist yet (the package creates it)"; return 0; }
  for p in $profiles; do if aws_logged_in "$p"; then log "aws $p: logged in as $SERVICE_USER"; else warn "aws $p: $SERVICE_USER is not logged in (init, start or run logs in)"; fi; done
  return 0
}

usage() { # grouped, wrapped to terminal width, bold when stdout is a terminal; no raw escapes otherwise
  local cols bold="" dim="" reset="" name_w=28 desc_w indent prog="${PROG_NAME:-$(basename "$0")}"
  cols="$(tput cols 2>/dev/null)"
  case "$cols" in ''|*[!0-9]*) cols=100 ;; esac
  [ "$cols" -ge 60 ] || cols=60
  [ "$cols" -le 120 ] || cols=120
  if [ -t 1 ] && command -v tput >/dev/null 2>&1; then
    bold="$(tput bold 2>/dev/null)"; dim="$(tput dim 2>/dev/null)"; reset="$(tput sgr0 2>/dev/null)"
  fi
  desc_w=$((cols - name_w - 4)); [ "$desc_w" -ge 36 ] || desc_w=36
  indent="$(printf '%*s' "$((name_w + 4))" '')"

  cmd() { # name desc: one row, name bold, desc wrapped and hanging-indented under it
    local n="$1" d="$2" first=1 line
    if [ "${#n}" -le "$name_w" ]; then printf '  %s%-*s%s  ' "$bold" "$name_w" "$n" "$reset"
    else printf '  %s%s%s\n%s' "$bold" "$n" "$reset" "$indent"; fi
    while IFS= read -r line; do
      line="${line%"${line##*[![:space:]]}"}"
      [ "$first" -eq 1 ] && { printf '%s\n' "$line"; first=0; continue; }
      printf '%s%s\n' "$indent" "$line"
    done < <(fold -s -w "$desc_w" <<<"$d")
  }
  section() { printf '\n%s%s%s\n' "$dim" "$1" "$reset"; }
  para() { fold -s -w "$cols" <<<"$1" | sed 's/[[:space:]]*$//'; }

  printf 'Usage: %s <command> [options]   (-h | --help for this text)\n' "$prog"

  section "Setup"
  cmd "init" "install prerequisites, check the novarc group and file access, apply the migrations, log in to AWS (the database comes from local-install.sh)"
  cmd "access" "check the novarc group, the owner's membership and the modes and ACLs of the novarc files"
  cmd "migrate" "apply the pending migrations (sqlx migrate run) with the URL from the env file"
  cmd "aws" "create $NOVARC_HOME/$NOVARC_AWS_DIR with the profiles, then the device-code login as $SERVICE_USER"
  cmd "logout" "log $SERVICE_USER out of AWS (removes cached SSO tokens and credentials of every profile); ./$prog aws logs in again"

  section "Data & Service (systemd)"
  cmd "ingest [--force] [--source KEY]" "one-off sync as $SERVICE_USER (HOME=$NOVARC_HOME, env from $ENV_FILE): $RUN_BINARY --config $RUN_CONFIG"
  cmd "trigger" "AWS login, then run the service once through systemd and print its result and invocation journal; exit 1 on failure"
  cmd "start [--interval V]" "AWS login as $SERVICE_USER, then start the timer (never enables it); V is ${INTERVALS//,/, } or default"
  cmd "stop" "stop the service, then the timer (timer is tried even when the service stop fails)"
  cmd "restart [--interval V]" "AWS login, reset-failed, restart the service (runs it once), then start the timer; exit 1 if timer is not active"

  section "Server (the packaged catalog-ctl, with sudo)"
  cmd "start | stop | restart | status server|https|all" "the REST server, its HTTPS front (https://localhost), or all: both and the sync timer; status https after an uninstall says whether anything still answers; prints started, stopped, restarted or already per unit; exit code of catalog-ctl. The word sync, or no word, means the sync commands of this help"
  cmd "logs server|https|all [--lines N] [--follow]" "journal of the server, of its HTTPS front, or of both and the sync"

  section "Inspect"
  cmd "status" "check binary, database, migrations, systemd service and timer, and AWS login per profile"
  cmd "logs [--lines N] [--follow] [--files-only | --journal-only]" "show the latest daily log (${LOG_FILE_PREFIX}_YYYY-MM-DD.log) in each log directory and the service journal"

  section "Build & Quality"
  cmd "build [--deb]" "cargo build --workspace --release; --deb also builds both .deb packages and the web test app's package for the host, and verifies the contents"
  cmd "install" "install both packages built by build --deb (sudo apt-get install; reinstalls when a packaged file differs)"
  cmd "purge [--database]" "uninstall both packages and keep the data; --database first removes the databases (test database too), both roles and the files the installer wrote; a second run prints already removed"
  cmd "deploy [--env NAME]" "build --deb, then $HOST_SCRIPT install for the host of NAME (default of $HOST_SCRIPT); exit code of the install"
  cmd "format" "cargo fmt over the workspace (rewrites files; prints already formatted when nothing changes)"
  cmd "test [--stage S] [--only T [--nocapture]]" "run stages S (fmt, lint, unit, integration, audit; repeatable, defaults to all) and print a PASS/FAIL table. --only T (requires --stage integration) runs target T of $ONLY_CRATE; audit enforces cargo audit --deny $AUDIT_DENY using $AUDIT_ACCEPTED"

  section "Installed Sync Config ($RUN_CONFIG)"
  cmd "config" "sync missing robot_data and release_notes tables and aws_profile lines from the repo config into $RUN_CONFIG (backup first)"
  cmd "prune" "remove [robot_data.KEY] tables from $RUN_CONFIG that are no longer in the repo config (backup first)"
  cmd "deny KEY [--profile P]" "denied-bucket test: set profile P (default $ROBOT_DENY_PROFILE) on [robot_data.KEY] in $RUN_CONFIG (backup first); restore with allow"
  cmd "allow" "restore all robot_data profiles in $RUN_CONFIG back to the repo config values"

  printf '\n'
  para "Every command prints one line per step (already ..., created, failed) and is idempotent. The database URL is read from $ENV_FILE and passed only via child environments (never printed). Shell AWS keys (${AWS_UNSET//,/, }) are unset for every aws, cargo and sqlx call."
  printf 'Settings: %s (deploy runs $HOST_SCRIPT).\n' "$(basename "$CONF")"
}

main() {
  load_conf
  trap cleanup EXIT
  local cmd="${1:-}"; [ "$#" -gt 0 ] && shift
  case "$cmd" in
    start|stop|restart|status|logs)
      if is_ctl_target "${1:-}"; then cmd_ctl "$cmd" "$@"; return $?; fi
      if [ "${1:-}" = sync ]; then shift; fi ;;
  esac
  case "$cmd" in
    init) cmd_init "$@" ;;
    access) cmd_access "$@" ;;
    migrate) cmd_migrate "$@" ;;
    aws) cmd_aws "$@" ;;
    logout) cmd_logout "$@" ;;
    deny) cmd_deny "$@" ;;
    allow) cmd_allow "$@" ;;
    install) cmd_install "$@" ;;
    purge) cmd_purge "$@" ;;
    config) cmd_config "$@" ;;
    prune) cmd_prune "$@" ;;
    build) cmd_build "$@" ;;
    format) cmd_format "$@" ;;
    test) cmd_test "$@" ;;
    status) cmd_status "$@" ;;
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    restart) cmd_restart "$@" ;;
    trigger) cmd_trigger "$@" ;;
    logs) cmd_logs "$@" ;;
    ingest) cmd_ingest "$@" ;;
    deploy) cmd_deploy "$@" ;;
    -h|--help|help) usage ;;
    '') usage; exit 2 ;;
    *) error "unknown command: $cmd"; usage; exit 2 ;;
  esac
}

main "$@"
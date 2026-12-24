# shellcheck shell=bash
# One-off data ingestion & log/journal inspection.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/data.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

# Runs as the service user: exports the NAME=value lines of the env file (as systemd's EnvironmentFile does), then execs the command.
LOAD_ENV='while IFS= read -r l || [ -n "$l" ]; do case "$l" in ""|"#"*) ;; [A-Za-z_]*=*) export "$l" ;; esac; done <"$1"; shift; exec "$@"'

cmd_ingest() {
  local -a args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --force) args+=(--force); shift ;;
      --source)
        [ "$#" -ge 2 ] && [[ "$2" =~ ^[A-Za-z0-9._-]+$ ]] || { error "ingest: --source needs a source key (letters, digits, . _ -)"; return 2; }
        args+=(--source "$2"); shift 2 ;;
      *) error "ingest: unknown option $1 (only --force and --source KEY are passed through)"; return 2 ;;
    esac
  done
  if [ ! -x "$RUN_BINARY" ]; then warn "not installed: $RUN_BINARY (./$PROG_NAME build --deb, then install the package)"; return 1; fi
  getent passwd "$SERVICE_USER" >/dev/null 2>&1 || { warn "not installed: user $SERVICE_USER (the package creates it)"; return 1; }
  prv_test -f "$RUN_CONFIG" || { warn "not installed: $RUN_CONFIG (the package creates it)"; return 1; }
  need_sudo || return 1
  env_get "$ENV_FILE" "$ENV_KEY" >/dev/null || { error "ingest: $ENV_KEY is not set in $ENV_FILE: run ./local-install.sh"; return 1; }
  ensure_service_aws || return 1
  log "ingest: as $SERVICE_USER: $RUN_BINARY --config $RUN_CONFIG ${args[*]-}"
  as_service env -i HOME="$NOVARC_HOME" PATH="$RUN_PATH" bash -c "$LOAD_ENV" _ "$ENV_FILE" "$RUN_BINARY" --config "$RUN_CONFIG" ${args[@]+"${args[@]}"}
  local rc=$?
  if [ "$rc" -eq 0 ]; then log "ingest: finished (exit 0)"; else error "ingest: failed (exit $rc); see: $PROG_NAME logs"; fi
  return $rc
}

newest_logs() { # prints the file of the latest day (<prefix>_YYYY-MM-DD.log) of each log directory
  local d f
  for d in "$CATALOG_REPO/$LOCAL_LOG_DIR" "$SYSTEM_LOG_DIR"; do
    [ -d "$d" ] || continue
    f="$(ls "$d"/"$LOG_FILE_PREFIX"_[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].log 2>/dev/null | sort | tail -1)"; [ -n "$f" ] && echo "$f"
  done
}

cmd_logs() {
  local lines="$LOG_LINES" follow=0 files=1 journal=1 f
  local -a found=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --lines) [ "$#" -ge 2 ] && [[ "$2" =~ ^[0-9]+$ ]] || { error "--lines needs a whole number"; return 2; }; lines="$2"; shift 2 ;;
      --follow) follow=1; shift ;;
      --files-only) journal=0; shift ;;
      --journal-only) files=0; shift ;;
      *) error "logs: unknown option $1"; return 2 ;;
    esac
  done
  if [ "$files" -eq 1 ]; then
    while IFS= read -r f; do [ -n "$f" ] && found+=("$f"); done <<<"$(newest_logs)"
    [ "${#found[@]}" -gt 0 ] || warn "files: no ${LOG_FILE_PREFIX}_YYYY-MM-DD.log file in $CATALOG_REPO/$LOCAL_LOG_DIR or $SYSTEM_LOG_DIR"
  fi
  if [ "$journal" -eq 1 ] && ! unit_installed "$UNIT"; then warn "journal: not installed ($UNIT)"; journal=0; fi
  if [ "$follow" -eq 1 ]; then
    [ "$journal" -eq 1 ] && { journalctl -u "$UNIT" -n "$lines" -f --no-pager & CHILDREN+=("$!"); }
    [ "${#found[@]}" -gt 0 ] && { tail -n "$lines" -F "${found[@]}" & CHILDREN+=("$!"); }
    [ "${#CHILDREN[@]}" -gt 0 ] && wait
    return 0
  fi
  for f in ${found[@]+"${found[@]}"}; do log "== $f (last $lines lines)"; tail -n "$lines" "$f"; done
  if [ "$journal" -eq 1 ]; then log "== journal $UNIT (last $lines lines)"; journalctl -u "$UNIT" -n "$lines" --no-pager; fi
  return 0
}
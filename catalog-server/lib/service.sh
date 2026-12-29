# shellcheck shell=bash
# systemd unit/timer lifecycle & interval overrides.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/service.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

unit_installed() { grep -q "^$1" <<<"$(systemctl list-unit-files "$1" 2>/dev/null)"; }

unit_running() { case "$(systemctl is-active "$1" 2>/dev/null)" in active|activating|reloading) return 0 ;; esac; return 1; } # a oneshot service is "activating" while it runs

interval_ok() { local i; IFS=',' read -ra i <<<"$INTERVALS"; for x in "${i[@]}" default; do [ "$1" = "$x" ] && return 0; done; return 1; }

dropin_text() { printf '[Timer]\nOnUnitActiveSec=\nOnUnitActiveSec=%s\nRandomizedDelaySec=0\n' "$1"; }

apply_interval() { # value or default
  local file="$DROPIN_DIR/$DROPIN_FILE" want
  need_sudo || return 1
  if [ "$1" = default ]; then
    if [ -e "$file" ]; then
      "${SUDO[@]}" rm -f "$file" && "${SUDO[@]}" rmdir "$DROPIN_DIR" 2>/dev/null
      "${SUDO[@]}" systemctl daemon-reload && log "interval: back to the packaged default (created)"
    else log "interval: already the packaged default"; fi
    return 0
  fi
  want="$(dropin_text "$1")"
  if [ -f "$file" ] && [ "$(cat "$file")" = "$want" ]; then log "interval: already $1"; return 0; fi
  private_tmp || { error "cannot create a temporary file"; return 1; }
  printf '%s\n' "$want" >"$PRIVATE_TMP"
  "${SUDO[@]}" install -d -m 0755 -o root -g root "$DROPIN_DIR" && "${SUDO[@]}" install -m 0644 -o root -g root "$PRIVATE_TMP" "$file.new" && "${SUDO[@]}" mv -f "$file.new" "$file" || { error "cannot write $file"; return 1; }
  "${SUDO[@]}" systemctl daemon-reload && log "interval: $1 (created; cleared by a reboot)"
}

reload_if_needed() { # daemon-reload when systemd reports the unit files changed; verified afterwards
  local u need=0
  for u in "$UNIT" "$TIMER"; do unit_installed "$u" && [ "$(systemctl show "$u" -p NeedDaemonReload --value 2>/dev/null)" = yes ] && need=1; done
  if [ "$need" -eq 0 ]; then log "systemd: unit files already loaded"; return 0; fi
  "${SUDO[@]}" systemctl daemon-reload || { error "daemon-reload failed"; return 1; }
  for u in "$UNIT" "$TIMER"; do
    if unit_installed "$u" && [ "$(systemctl show "$u" -p NeedDaemonReload --value 2>/dev/null)" = yes ]; then error "systemd still reports $u needs a daemon-reload"; return 1; fi
  done
  log "systemd: daemon-reload (created)"
}

clear_failed() { # a failed state counts towards the start limit (5 starts in 10 s), so it is cleared before every start
  local state
  state="$(systemctl show "$UNIT" -p ActiveState --value 2>/dev/null)"
  "${SUDO[@]}" systemctl reset-failed "$UNIT" >/dev/null 2>&1 || { error "reset-failed of $UNIT failed"; return 1; }
  if [ "$state" = failed ]; then log "service: failed state cleared (created)"; else log "service: no failed state (already clear)"; fi
}

warn_not_enabled() {
  local e; e="$(systemctl is-enabled "$TIMER" 2>/dev/null)"
  [ "$e" = enabled ] || warn "timer: ${e:-not enabled}; the package enables it at install, reinstall the package to fix (this script does not enable it)"
}

parse_interval_args() { # sets caller's interval and interval_given for start and restart
  interval=""; interval_given=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --interval) [ "$#" -ge 2 ] || { error "--interval needs a value"; return 2; }; interval="$2"; interval_given=1; shift 2 ;;
      *) error "unknown option $1"; return 2 ;;
    esac
  done
  [ "$interval_given" -eq 0 ] || interval_ok "$interval" || { error "--interval must be one of: ${INTERVALS//,/, }, default"; return 2; }
  return 0
}

cmd_start() {
  local interval interval_given rc
  parse_interval_args "$@"; rc=$?; [ "$rc" -eq 0 ] || return "$rc"
  need_repo || return 1
  if ! unit_installed "$TIMER"; then warn "not installed: $TIMER (nothing to start)"; return 0; fi
  ensure_service_aws || return 1
  need_sudo || return 1
  [ "$interval_given" -eq 0 ] || apply_interval "$interval" || return 1
  reload_if_needed || return 1
  warn_not_enabled
  if systemctl is-active --quiet "$TIMER"; then log "timer: already running"; return 0; fi
  clear_failed || return 1
  "${SUDO[@]}" systemctl start "$TIMER" >/dev/null 2>&1 || { error "could not start $TIMER"; return 1; }
  systemctl is-active --quiet "$TIMER" && log "timer: started (created)" || { error "timer did not become active"; return 1; }
}

cmd_stop() {
  local rc=0
  if ! unit_installed "$TIMER" && ! unit_installed "$UNIT"; then warn "not installed: $TIMER, $UNIT (nothing to stop)"; return 0; fi
  need_sudo || return 1
  if unit_installed "$UNIT"; then
    if unit_running "$UNIT"; then
      if "${SUDO[@]}" systemctl stop "$UNIT"; then log "service: stopped (created)"; else error "could not stop $UNIT"; rc=1; fi
    else log "service: already stopped"; fi
  fi
  if unit_installed "$TIMER"; then
    if systemctl is-active --quiet "$TIMER"; then
      if "${SUDO[@]}" systemctl stop "$TIMER"; then log "timer: stopped (created)"; else error "could not stop $TIMER"; rc=1; fi
    else log "timer: already stopped"; fi
  fi
  return "$rc"
}

cmd_restart() {
  local interval interval_given rc=0
  parse_interval_args "$@"; rc=$?; [ "$rc" -eq 0 ] || return "$rc"
  need_repo || return 1
  if ! unit_installed "$TIMER" || ! unit_installed "$UNIT"; then warn "not installed: $UNIT, $TIMER (nothing to restart)"; return 0; fi
  ensure_service_aws || return 1
  need_sudo || return 1
  [ "$interval_given" -eq 0 ] || apply_interval "$interval" || return 1
  reload_if_needed || return 1
  warn_not_enabled
  clear_failed || return 1
  if "${SUDO[@]}" systemctl restart "$UNIT"; then log "service: restarted (created); its run finished"; else error "service: the restarted run failed; see: $PROG_NAME logs"; rc=1; fi
  "${SUDO[@]}" systemctl start "$TIMER" >/dev/null 2>&1 || { error "could not start $TIMER"; return 1; }
  if systemctl is-active --quiet "$TIMER"; then log "timer: active"; else error "timer is not active after the restart"; return 1; fi
  return "$rc"
}

cmd_trigger() {
  local rc=0 props id result code
  need_repo || return 1
  if ! unit_installed "$UNIT"; then warn "not installed: $UNIT (nothing to trigger)"; return 0; fi
  ensure_service_aws || return 1
  need_sudo || return 1
  reload_if_needed || return 1
  clear_failed || return 1
  log "trigger: starting $UNIT through systemd (blocks until the run ends)"
  "${SUDO[@]}" systemctl start "$UNIT" >/dev/null 2>&1 || rc=1
  props="$(systemctl show "$UNIT" -p InvocationID -p Result -p ExecMainStatus 2>/dev/null)"
  id="$(sed -n 's/^InvocationID=//p' <<<"$props")"; result="$(sed -n 's/^Result=//p' <<<"$props")"; code="$(sed -n 's/^ExecMainStatus=//p' <<<"$props")"
  if [ -n "$id" ]; then
    log "trigger: journal of invocation $id"
    journalctl "_SYSTEMD_INVOCATION_ID=$id" --no-pager 2>&1 || warn "trigger: journal not readable by this user"
  else warn "trigger: systemd reports no invocation id"; fi
  if [ "$rc" -eq 0 ] && [ "$result" = success ]; then log "trigger: service result success (exit ${code:-0})"; return 0; fi
  error "trigger: service FAILED (result ${result:-unknown}, exit ${code:-unknown}); see the journal lines above"
  return 1
}
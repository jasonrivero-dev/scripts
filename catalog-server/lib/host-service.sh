# shellcheck shell=bash
# start, stop, restart and purge of catalog-host.sh; the host side is the packaged catalog-ctl, catalog-install and dpkg.

SERVICE_TARGETS="server sync all"
EXIT_INTERRUPTED=130

is_service_command() { case "$1" in start|stop|restart|logs) return 0 ;; *) return 1 ;; esac; }

cmd_service() { # $1 = start|stop|restart; runs catalog-ctl with the target and returns its exit code
  local target="${CMD_ARG:-all}"
  case " $SERVICE_TARGETS " in *" $target "*) ;; *) error "$1: unknown target $target (use: $SERVICE_TARGETS)"; return "$EXIT_USAGE" ;; esac
  reachable "$1" || return "$EXIT_FAIL"
  rq sudo -n "$CTL" "$1" "$target"
}

cmd_logs() { # catalog-ctl logs with the target and options; an interrupted --follow is a normal end
  local target="${CMD_ARG:-all}" args=() rc=0
  case " $SERVICE_TARGETS " in *" $target "*) ;; *) error "logs: unknown target $target (use: $SERVICE_TARGETS)"; return "$EXIT_USAGE" ;; esac
  [ -z "$LINES_ARG" ] || [[ "$LINES_ARG" =~ ^[1-9][0-9]*$ ]] || { error "logs: --lines needs a whole number of 1 or more"; return "$EXIT_USAGE"; }
  [ -z "$LINES_ARG" ] || args+=(--lines "$LINES_ARG")
  [ "$FOLLOW" -eq 0 ] || args+=(--follow)
  reachable logs || return "$EXIT_FAIL"
  rq sudo -n "$CTL" logs "$target" ${args[@]+"${args[@]}"} || rc=$?
  [ "$FOLLOW" -eq 1 ] && [ "$rc" -eq "$EXIT_INTERRUPTED" ] && rc=0
  return "$rc"
}

status_ctl() { # catalog-ctl status first: its lines are shown and a non-zero exit is a failed fact
  local rc=0
  rq sudo -n "$CTL" status all || rc=$?
  if [ "$rc" -eq 0 ]; then item_ok "catalog-ctl status all"; else item_fail "catalog-ctl status all exited $rc"; fi
}

purge_data() { # catalog-install --drop-data --yes; without the installer, the secrets file tells whether data is left
  local rc=0
  if ! rq_ok sudo -n test -x "$INSTALLER"; then
    if rq_ok sudo -n test -e "$SECRETS_FILE"; then error "purge: the data is still on the host but the installer that removes it is not: run install, then purge --database again"; return "$EXIT_FAIL"; fi
    log "database: already removed"; return 0
  fi
  rq sudo -n "$INSTALLER" --drop-data --yes || rc=$?
  [ "$rc" -eq 0 ] || { error "purge: --drop-data failed with exit $rc; the packages are kept"; return "$rc"; }
  log "database: removed"
}

purge_packages() { # removes each installed package; the server first
  local name
  for name in "$SERVER_PACKAGE_NAME" "$PACKAGE_NAME"; do
    if [ -z "$(rq dpkg-query -W -f='${Version}' "$name" 2>/dev/null)" ]; then log "package $name: already removed"; continue; fi
    dpkg_wait rq sudo -n dpkg --purge "$name" || { error "purge: dpkg --purge $name failed"; return 1; }
    [ -z "$(rq dpkg-query -W -f='${Version}' "$name" 2>/dev/null)" ] || { error "purge: $name is still installed after dpkg --purge"; return 1; }
    log "package $name: removed"
  done
}

cmd_purge() {
  reachable purge || return "$EXIT_FAIL"
  if [ "$DATABASE" -eq 1 ]; then purge_data || return $?; fi
  purge_packages || return "$EXIT_FAIL"
}

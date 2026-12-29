# shellcheck shell=bash
# start, stop, restart and purge of catalog-host.sh; the host side is the packaged catalog-ctl, catalog-install and dpkg.

SERVICE_TARGETS="server https sync web all"
EXIT_INTERRUPTED=130

is_service_command() { case "$1" in start|stop|restart|logs) return 0 ;; *) return 1 ;; esac; }

target_ok() { # $1 = command, $2 = target
  case " $SERVICE_TARGETS " in *" $2 "*) ;; *) error "$1: unknown target $2 (use: $SERVICE_TARGETS)"; return "$EXIT_USAGE" ;; esac
  [ "$2" != web ] || web_enabled || { error "$1: the web test app is not used in $ENV_NAME (WEB_TEST_ENVS)"; return "$EXIT_USAGE"; }
}

with_web() { [ "$1" = web ] || { [ "$1" = all ] && web_enabled && [ -n "$(web_version_on_host)" ]; }; } # does target $1 include the web test app

cmd_service() { # $1 = start|stop|restart; catalog-ctl with the target, then the web test app; the first failure is the exit code
  local target="${CMD_ARG:-all}" rc=0
  target_ok "$1" "$target" || return "$EXIT_USAGE"
  reachable "$1" || return "$EXIT_FAIL"
  if [ "$target" != web ]; then rq sudo -n "$CTL" "$1" "$target" || rc=$?; fi
  if with_web "$target"; then web_service "$1" || { [ "$rc" -ne 0 ] || rc=$EXIT_FAIL; }; fi
  return "$rc"
}

cmd_logs() { # catalog-ctl logs with the target and options, or the app's journal; an interrupted --follow is a normal end
  local target="${CMD_ARG:-all}" args=() rc=0
  target_ok logs "$target" || return "$EXIT_USAGE"
  [ -z "$LINES_ARG" ] || [[ "$LINES_ARG" =~ ^[1-9][0-9]*$ ]] || { error "logs: --lines needs a whole number of 1 or more"; return "$EXIT_USAGE"; }
  [ -z "$LINES_ARG" ] || args+=(--lines "$LINES_ARG")
  [ "$FOLLOW" -eq 0 ] || args+=(--follow)
  reachable logs || return "$EXIT_FAIL"
  if [ "$target" != web ]; then rq sudo -n "$CTL" logs "$target" ${args[@]+"${args[@]}"} || rc=$?; fi
  if [ "$target" = web ] || { [ "$FOLLOW" -eq 0 ] && with_web "$target"; }; then web_logs || rc=$?; fi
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

remove_package() { # $1 = name; dpkg --purge when it is installed
  if [ -z "$(rq dpkg-query -W -f='${Version}' "$1" 2>/dev/null)" ]; then log "package $1: already removed"; return 0; fi
  dpkg_wait rq sudo -n dpkg --purge "$1" || { error "purge: dpkg --purge $1 failed"; return 1; }
  [ -z "$(rq dpkg-query -W -f='${Version}' "$1" 2>/dev/null)" ] || { error "purge: $1 is still installed after dpkg --purge"; return 1; }
  log "package $1: removed"
}

cmd_purge() { # the app first, then the data when asked, then the server and the sync
  reachable purge || return "$EXIT_FAIL"
  ! web_enabled || purge_web || return "$EXIT_FAIL"
  if [ "$DATABASE" -eq 1 ]; then purge_data || return $?; fi
  remove_package "$SERVER_PACKAGE_NAME" && remove_package "$PACKAGE_NAME" || return "$EXIT_FAIL"
}

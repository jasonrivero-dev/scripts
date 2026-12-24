# shellcheck shell=bash
# Server control and package removal on this machine, with the words of catalog-host.sh; the work is done by the packaged catalog-ctl and catalog-install.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/local-service.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

EXIT_INTERRUPTED=130
CURL_REFUSED=7

is_ctl_target() { case "$1" in server|https|all) return 0 ;; *) return 1 ;; esac; }

removed_front_status() { # without the package: only a refused connection proves that nothing answers at HTTPS_URL; always returns 1, as nothing runs
  local rc=0
  curl -s -o /dev/null -m "$HTTPS_TIMEOUT_SECONDS" "$HTTPS_URL" 2>/dev/null || rc=$?
  if [ "$rc" -eq "$CURL_REFUSED" ]; then log "https: not installed, nothing answers at $HTTPS_URL"
  else error "https: not installed, but another program still answers at $HTTPS_URL"; fi
  return 1
}

cmd_ctl() { # $1 = start|stop|restart|status|logs, $2 = server|https|all; returns the exit code of catalog-ctl
  local action="$1" target="$2" ctl follow=0 rc=0
  local -a args=()
  shift 2
  while [ "$#" -gt 0 ]; do
    case "$action $1" in
      "logs --lines") [ "$#" -ge 2 ] && [[ "$2" =~ ^[1-9][0-9]*$ ]] || { error "logs: --lines needs a whole number of 1 or more"; return 2; }; args+=(--lines "$2"); shift 2 ;;
      "logs --follow") follow=1; args+=(--follow); shift ;;
      *) error "$action $target: unknown option $1"; return 2 ;;
    esac
  done
  ctl="$(host_conf_value CTL)" || return 1
  if [ ! -x "$ctl" ] && [ "$action $target" = "status https" ]; then removed_front_status; return $?; fi
  [ -x "$ctl" ] || { error "$action: $ctl is missing: install the packages first (./$PROG_NAME install)"; return 1; }
  need_sudo || return 1
  "${SUDO[@]}" "$ctl" "$action" "$target" ${args[@]+"${args[@]}"} || rc=$?
  [ "$follow" -eq 1 ] && [ "$rc" -eq "$EXIT_INTERRUPTED" ] && rc=0
  return "$rc"
}

local_purge_data() { # test database first: the roles cannot be dropped while it exists; then the packaged --drop-data
  local installer rc=0
  installer="$(host_conf_value INSTALLER)" || return 1
  if [ ! -x "$installer" ]; then
    if prv_test -e "$SECRETS_FILE"; then error "purge: the data is still here but the installer that removes it is not: run ./$PROG_NAME install, then purge --database again"; return 1; fi
    log "database: already removed"; return 0
  fi
  "$SCRIPT_DIR/local-test-db.sh" --drop || { error "purge: the test database was not dropped; the packages are kept"; return 1; }
  "${SUDO[@]}" "$installer" --drop-data --yes || rc=$?
  [ "$rc" -eq 0 ] || { error "purge: --drop-data failed with exit $rc; the packages are kept"; return "$rc"; }
  log "database: removed"
}

local_purge_packages() { # removes each installed package; the server first
  local name
  for name in "$SERVER_PACKAGE_NAME" "$PACKAGE_NAME"; do
    if [ -z "$(dpkg-query -W -f='${Version}' "$name" 2>/dev/null)" ]; then log "package $name: already removed"; continue; fi
    dpkg_wait "${SUDO[@]}" dpkg --purge "$name" || { error "purge: dpkg --purge $name failed"; return 1; }
    [ -z "$(dpkg-query -W -f='${Version}' "$name" 2>/dev/null)" ] || { error "purge: $name is still installed after dpkg --purge"; return 1; }
    log "package $name: removed"
  done
}

cmd_purge() {
  local database=0
  while [ "$#" -gt 0 ]; do case "$1" in --database) database=1; shift ;; *) error "purge: unknown option $1"; return 2 ;; esac; done
  need_sudo || return 1
  if [ "$database" -eq 1 ]; then local_purge_data || return $?; fi
  local_purge_packages
}

# shellcheck shell=bash
# The web test app on the catalog host (environments of WEB_TEST_ENVS): install, token, control, checks and removal.

API_TOKEN_SCRIPT="$SCRIPT_DIR/api-token.sh"
HTTPS_PROBE_PATH=/bundle-versions
HTTPS_PROBE_STATUS=401
PAGE_STATUS=200

web_enabled() { case " $WEB_TEST_ENVS " in *" $ENV_NAME "*) return 0 ;; *) return 1 ;; esac; }
web_version_on_host() { rq dpkg-query -W -f='${Version}' "$WEB_PACKAGE_NAME" 2>/dev/null; }
web_running() { rq_ok systemctl is-active "$WEB_UNIT"; }
web_page_url() { printf 'http://%s/' "$H_ALIAS"; }

token_script() { "$API_TOKEN_SCRIPT" --name "host-$ENV_NAME" --ttl "$HOST_TOKEN_TTL_SECONDS" "$@"; }

send_token() { # $1 = remote work dir; signs or keeps the laptop's token, then replaces the host's file when it differs
  local file="$STATE_DIR/host-$ENV_NAME-token.jwt" args=()
  [ "$NEW_TOKEN" -eq 0 ] || args=(--new)
  token_script ${args[@]+"${args[@]}"} || { error "token: signing on the laptop failed"; return 1; }
  host_transport put "$file" "$1/web-token" || { error "token: upload failed"; return 1; }
  if rq_ok sudo -n cmp -s "$1/web-token" "$WEB_TOKEN_FILE"; then log "host token: already $WEB_TOKEN_FILE"; return 0; fi
  rq sudo -n install -o "$WEB_USER" -g "$WEB_USER" -m 600 "$1/web-token" "$WEB_TOKEN_FILE" || { error "token: cannot write $WEB_TOKEN_FILE"; return 1; }
  log "host token: created $WEB_TOKEN_FILE"
}

start_web() {
  if web_running; then log "web test app: already running"; return 0; fi
  rq sudo -n systemctl start "$WEB_UNIT" && web_running || { error "web test app: did not start; see: $(basename "$0") logs web"; return 1; }
  log "web test app: started, open $(web_page_url)"
}

install_web() { # $1 = remote work dir; runs after the packaged installer
  install_packages "$1" "$WEB_PACKAGE_NAME:$WEB_DEB" && send_token "$1" && start_web
}

cmd_token() {
  local work rc=0
  web_enabled || { error "token: the web test app is not used in $ENV_NAME (WEB_TEST_ENVS)"; return "$EXIT_FAIL"; }
  reachable token || return "$EXIT_FAIL"
  [ -n "$(web_version_on_host)" ] || { error "token: the web test app is not installed on $H_ALIAS: run install"; return "$EXIT_FAIL"; }
  work="$(rq mktemp -d -t "$REMOTE_TMP_PREFIX.XXXXXX")" && [ -n "$work" ] || { error "token: cannot make a work directory on the host"; return "$EXIT_FAIL"; }
  { send_token "$work" && start_web; } || rc=$EXIT_FAIL
  rq rm -rf "$work"
  return "$rc"
}

web_service() { # $1 = start|stop|restart
  case "$1" in
    start) start_web ;;
    stop) if ! web_running; then log "web test app: already stopped"; return 0; fi
      rq sudo -n systemctl stop "$WEB_UNIT" || { error "web test app: did not stop"; return 1; }
      log "web test app: stopped" ;;
    restart) rq sudo -n systemctl restart "$WEB_UNIT" && web_running || { error "web test app: did not restart; see: $(basename "$0") logs web"; return 1; }
      log "web test app: restarted" ;;
  esac
}

web_logs() { # LINES_ARG and FOLLOW as for catalog-ctl logs
  local args=(-u "$WEB_UNIT" -n "${LINES_ARG:-$WEB_LOG_LINES}" -o short-iso --no-pager)
  [ "$FOLLOW" -eq 0 ] || args+=(-f)
  rq sudo -n journalctl "${args[@]}"
}

check_web() { # part of check: changes nothing
  if [ -n "$(web_deb)" ]; then item_ok "local package file $WEB_PACKAGE_NAME"
  else item_missing "local package file $WEB_PACKAGE_NAME (build it with: ./cat-ctl.sh build --deb)"; fi
  if [ -n "$(web_version_on_host)" ]; then item_ok "package $WEB_PACKAGE_NAME"; else item_missing "package $WEB_PACKAGE_NAME (run install)"; fi
  if rq_ok sudo -n test -s "$WEB_TOKEN_FILE"; then item_ok "host token $WEB_TOKEN_FILE"; else item_missing "host token $WEB_TOKEN_FILE (run token)"; fi
}

status_token() { # when the token ends; the host must hold the laptop's current one
  local out hash
  if [ -z "$(web_version_on_host)" ]; then return; fi
  out="$(token_script --check 2>&1)" || { item_fail "host token has ended or is not valid: run $(basename "$0") token"; return; }
  hash="$(sha256sum <"$STATE_DIR/host-$ENV_NAME-token.jwt")"
  if [ "$(rq sudo -n cat "$WEB_TOKEN_FILE" 2>/dev/null | sha256sum)" != "$hash" ]; then item_fail "host token differs from the laptop's: run $(basename "$0") token"; return; fi
  item_ok "host token valid until $(sed -n 's/.*expires \([^,]*\),.*/\1/p' <<<"$out")"
}

status_web() {
  local code
  status_package "$WEB_PACKAGE_NAME" "$(web_deb)"
  if web_running; then item_ok "web test app is running"; else item_fail "web test app is not running"; fi
  code="$(rq curl -s -o /dev/null -w '%{http_code}' --max-time "$PROBE_TIMEOUT_SECONDS" "$WEB_HOST_API_URL$HTTPS_PROBE_PATH" 2>/dev/null)"
  if [ "$code" = "$HTTPS_PROBE_STATUS" ]; then item_ok "$WEB_HOST_API_URL answers on the host with a trusted certificate"
  else item_fail "$WEB_HOST_API_URL does not answer $HTTPS_PROBE_STATUS on the host (got ${code:-nothing})"; fi
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$PROBE_TIMEOUT_SECONDS" "$(web_page_url)" 2>/dev/null)"
  if [ "$code" = "$PAGE_STATUS" ]; then item_ok "$(web_page_url) opens from this laptop"
  else item_fail "$(web_page_url) does not open from this laptop (got ${code:-nothing}): in the AWS firewall of the host, allow HTTP port 80 from your address"; fi
  status_token
}

purge_web() { # removes the package and its token, and with --database the notes of earlier versions; runs before the catalog packages
  remove_package "$WEB_PACKAGE_NAME" || return 1
  [ "$DATABASE" -eq 1 ] || return 0
  if ! rq_ok sudo -n test -e "$WEB_STATE_DIR"; then log "web test notes: already removed"; return 0; fi
  rq sudo -n rm -rf "$WEB_STATE_DIR" || { error "purge: cannot remove $WEB_STATE_DIR"; return 1; }
  log "web test notes: removed"
}

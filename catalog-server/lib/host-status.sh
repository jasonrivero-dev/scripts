# shellcheck shell=bash
# status of catalog-host.sh: catalog-ctl status, then the read-only facts catalog-ctl does not report.

status_package() { # $1 = name, $2 = local .deb or empty
  local name="$1" have want=""
  have="$(rq dpkg-query -W -f='${Version}' "$name" 2>/dev/null)"
  [ -z "$2" ] || want="$(dpkg-deb -f "$2" Version 2>/dev/null)"
  if [ -z "$have" ]; then item_fail "package $name is not installed"; return; fi
  if [ -z "$want" ]; then warn "no local .deb to compare"; item_ok "package $name $have"; return; fi
  if [ "$have" = "$want" ] && ! same_content "$name" "$2" rq; then item_fail "package $name $have was built again since: run install"; return; fi
  if [ "$have" = "$want" ]; then item_ok "package $name $have equals the local .deb"
  else item_fail "package $name $have, local .deb $want"; fi
}

status_config() {
  local got want="$INSTALLED_CONFIG_MODE root:$SERVICE_GROUP"
  got="$(rq sudo -n stat -c '%a %U:%G' "$INSTALLED_CONFIG" 2>/dev/null)"
  if [ "$got" = "$want" ]; then item_ok "config $INSTALLED_CONFIG is $got"; else item_fail "config $INSTALLED_CONFIG is '${got:-missing}', expected $want"; fi
}

server_probe() { # $1 = path; HTTP status of AWS_CREDENTIALS_URL (000: no answer) from inside the control group $1, or from the host when it is empty
  printf '%s\n' "[ -z '$1' ] || echo \$\$ >'/sys/fs/cgroup$1/cgroup.procs' || exit 1" \
    "exec curl -s -m $PROBE_TIMEOUT_SECONDS -o /dev/null -w '%{http_code}' '$AWS_CREDENTIALS_URL'" | host_transport run sudo -n bash -s 2>/dev/null
}

status_server_account() { # the server has its own account, reads no file of the sync and gets no AWS credentials
  local user group f inside outside
  user="$(rq ps -o user:32= -p "$(rq systemctl show -p MainPID --value "$SERVER_UNIT" 2>/dev/null)" 2>/dev/null | tr -d ' ')"
  if [ "$user" != "$SERVER_USER" ]; then item_fail "$SERVER_UNIT runs as '${user:-nothing}', expected $SERVER_USER"; return; fi
  item_ok "$SERVER_UNIT runs as $SERVER_USER"
  for f in "$SECRETS_FILE" "$ENV_FILE"; do
    if rq_ok sudo -n -u "$SERVER_USER" test -r "$f"; then item_fail "$SERVER_USER can read $f"; else item_ok "$SERVER_USER cannot read $f"; fi
  done
  group="$(rq systemctl show -p ControlGroup --value "$SERVER_UNIT" 2>/dev/null)"
  [ -n "$group" ] || { item_fail "$SERVER_UNIT has no control group"; return; }
  inside="$(server_probe "$group")"; outside="$(server_probe "")"
  if [ "$inside" = 000 ] && [ "${outside:-000}" != 000 ]; then item_ok "$SERVER_UNIT cannot reach the AWS credentials of the host"
  else item_fail "AWS credentials of the host: the server gets '${inside:-no test}' (expected 000), the host itself '${outside:-no test}' (expected an answer)"; fi
}

status_buckets() { # one line per robot_data bucket: can the service user list it with its profile
  local key bucket profile why
  while read -r key bucket profile; do
    [ -n "$key" ] || continue
    if why="$(service_aws s3api list-objects-v2 --bucket "$bucket" --max-items 1 --profile "$profile")"; then item_ok "bucket $key ($bucket) readable with profile $profile"
    else item_fail "bucket $key ($bucket) not readable with profile $profile: $why"; fi
  done <<<"$TABLES"
}

status_timer() {
  if rq_ok systemctl is-enabled "$TIMER" && rq_ok systemctl is-active "$TIMER"; then item_ok "timer $TIMER enabled and active"
  else item_fail "timer $TIMER is not enabled and active"; fi
}

status_sync() { # one sync run; the journal of the run holds one line per robot data bucket and notes table
  local out exit_line key bucket profile line failed
  out="$(printf '%s\n' "start=\$(date '+%Y-%m-%d %H:%M:%S')" \
    "timeout $SYNC_WAIT_SECONDS sudo -n systemctl start --wait $UNIT; rc=\$?" \
    "sudo -n journalctl -u $UNIT --since \"\$start\" -o cat --no-pager" 'echo "SYNC_EXIT=$rc"' | host_transport run bash -s 2>/dev/null)"
  exit_line="$(grep '^SYNC_EXIT=' <<<"$out" | tail -1)"
  if [ "$exit_line" = "SYNC_EXIT=0" ]; then item_ok "sync run exited 0"; else
    item_fail "sync run exited ${exit_line#SYNC_EXIT=}; its last log lines:"
    grep -v '^SYNC_EXIT=' <<<"$out" | tail -n "$SYNC_FAIL_LOG_LINES" | sed 's/^/    /' >&2
  fi
  while IFS= read -r line; do [ -z "$line" ] || item_fail "sync run: $line"; done <<<"$(grep -o 'not read: .*' <<<"$out")"
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    line="$(grep -o "release notes '$key': [0-9]* entries read.*" <<<"$out" | tail -1)"
    if [ -n "$line" ]; then item_ok "$line"; else item_fail "sync run has no release notes line for $key"; fi
  done <<<"$NOTES_KEYS"
  while read -r key bucket profile; do
    [ -n "$key" ] || continue
    line="$(grep -F "robot data '$key':" <<<"$out" | tail -1)"
    if [ -z "$line" ]; then item_fail "sync run has no robot data line for $key"; continue; fi
    failed="$(sed -n -E 's/.*[^0-9]([0-9]+) failed.*/\1/p' <<<"$line")"
    if [ "$failed" = 0 ]; then item_ok "robot data '$key' reported, 0 failed"; else item_fail "robot data '$key': ${failed:-unreadable} failed"; fi
  done <<<"$TABLES"
}

cmd_status() {
  reachable status || return "$EXIT_FAIL"
  TABLES="$(robot_tables)"; NOTES_KEYS="$(notes_keys)"
  status_ctl
  status_package "$PACKAGE_NAME" "$(local_deb "$PACKAGE_NAME")"
  status_config
  status_server_account
  [ -n "$TABLES" ] || item_fail "no [robot_data.*] tables in $INSTALLED_CONFIG"
  status_buckets
  status_timer
  status_sync
  ! web_enabled || status_web
  [ "$FAILED" -eq 0 ]
}

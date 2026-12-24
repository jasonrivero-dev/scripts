# shellcheck shell=bash
# status of catalog-host.sh: catalog-ctl status, then the read-only facts catalog-ctl does not report.

status_package() {
  local have want
  have="$(host_version)"; want="$(local_deb_version)"
  if [ -z "$have" ]; then item_fail "package $PACKAGE_NAME is not installed"; return; fi
  if [ -z "$want" ]; then warn "no local .deb to compare"; item_ok "package $PACKAGE_NAME $have"; return; fi
  if [ "$have" = "$want" ]; then item_ok "package $PACKAGE_NAME $have equals the local .deb"
  else item_fail "package $PACKAGE_NAME $have, local .deb $want"; fi
}

status_config() {
  local got want="$INSTALLED_CONFIG_MODE root:$SERVICE_GROUP"
  got="$(rq sudo -n stat -c '%a %U:%G' "$INSTALLED_CONFIG" 2>/dev/null)"
  if [ "$got" = "$want" ]; then item_ok "config $INSTALLED_CONFIG is $got"; else item_fail "config $INSTALLED_CONFIG is '${got:-missing}', expected $want"; fi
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

status_sync() { # one sync run; the journal of the run holds one robot data line per bucket
  local out exit_line key bucket profile line failed
  out="$(printf '%s\n' "start=\$(date '+%Y-%m-%d %H:%M:%S')" \
    "timeout $SYNC_WAIT_SECONDS sudo -n systemctl start --wait $UNIT; rc=\$?" \
    "sudo -n journalctl -u $UNIT --since \"\$start\" -o cat --no-pager" 'echo "SYNC_EXIT=$rc"' | host_transport run bash -s 2>/dev/null)"
  exit_line="$(grep '^SYNC_EXIT=' <<<"$out" | tail -1)"
  if [ "$exit_line" = "SYNC_EXIT=0" ]; then item_ok "sync run exited 0"; else
    item_fail "sync run exited ${exit_line#SYNC_EXIT=}; its last log lines:"
    grep -v '^SYNC_EXIT=' <<<"$out" | tail -n "$SYNC_FAIL_LOG_LINES" | sed 's/^/    /' >&2
  fi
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
  TABLES="$(robot_tables)"
  status_ctl
  status_package
  status_config
  [ -n "$TABLES" ] || item_fail "no [robot_data.*] tables in $INSTALLED_CONFIG"
  status_buckets
  status_timer
  status_sync
  [ "$FAILED" -eq 0 ]
}

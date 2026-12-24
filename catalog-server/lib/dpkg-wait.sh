# shellcheck shell=bash
# Runs dpkg on this machine or on the host and waits while another package program holds the dpkg lock.

dpkg_wait() { # command that runs dpkg; repeated only on the lock error, which dpkg reports before it changes anything
  local out rc waited=0
  while :; do
    rc=0; out="$("$@" 2>&1 >/dev/null)" || rc=$?
    if [ "$rc" -eq 0 ] || [[ "$out" != *"lock was locked by another process"* ]] || [ "$waited" -ge "$DPKG_LOCK_WAIT_SECONDS" ]; then break; fi
    [ "$waited" -gt 0 ] || log "packages: another package program is running, waiting up to $DPKG_LOCK_WAIT_SECONDS seconds"
    sleep "$DPKG_LOCK_POLL_SECONDS"; waited=$((waited + DPKG_LOCK_POLL_SECONDS))
  done
  [ -z "$out" ] || printf '%s\n' "$out" >&2
  return "$rc"
}

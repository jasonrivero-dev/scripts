# shellcheck shell=bash
# Steps of installer-e2e.sh. Each step stops the whole test at its first failed check. Output of a command is kept in $out, its exit code in $rc.

PASSED=0; out=""; rc=0

pass() { PASSED=$((PASSED + 1)); log "pass: $*"; }
fail() { error "fail: $*"; exit 1; }
expect_rc() { if [ "$3" = "$2" ]; then pass "$1 (exit $3)"; else fail "$1: expected exit $2, got $3"; fi; }
expect_same() { if [ "$3" = "$2" ]; then pass "$1"; else fail "$1: expected '$2', got '$3'"; fi; }
expect_text() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1: output lacks '$2'" ;; esac; }
expect_no_text() { case "$3" in *"$2"*) fail "$1: output has '$2'" ;; *) pass "$1" ;; esac; }
capture() { out="$("$@" 2>&1)"; rc=$?; }

host() { "$SCRIPT_DIR/catalog-host.sh" --env "$ENV_NAME" "$@"; }
inst() { rq sudo -n "$INSTALLER" "$@"; }
unit_state() { rq systemctl is-active "$1" 2>/dev/null || true; }
unit_since() { rq systemctl show -p ActiveEnterTimestamp --value "$1"; }

probe() { # $1 = token file or empty; prints the HTTP status the read API gives; the token reaches curl through standard input only
  local url="http://$API_BIND$PROBE_PATH" cmd
  cmd="$(printf '%q ' curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "$PROBE_BODY")"
  if [ -n "$1" ]; then
    { printf 'Authorization: Bearer '; tr -d '\n' <"$1"; printf '\n'; } | host_transport run "$cmd -H @- $(printf '%q' "$url")"
  else
    host_transport run "$cmd $(printf '%q' "$url")" </dev/null
  fi
}

wait_server() { # the server listens when the probe gets any status
  local start=$SECONDS
  while [ "$(probe "")" = 000 ]; do
    [ $((SECONDS - start)) -lt "$SERVER_WAIT_SECONDS" ] || fail "server: no answer within $SERVER_WAIT_SECONDS seconds"
    sleep "$SERVER_POLL_SECONDS"
  done
}

expect_api() { # $1 = description, $2 = token file or empty, $3 = wanted status
  local got
  got="$(probe "$2")"
  expect_rc "$1: status" "$3" "$got"
}

put_file() { host_transport put "$1" "$WORK_HOST/$(basename "$1")" || fail "upload of $1"; }

step_clean() {
  log "== clean start"
  capture host purge --database; expect_rc "purge --database" 0 "$rc"
}

step_debs_only() {
  log "== both packages without the installer"
  capture host aws-cli; expect_rc "aws-cli" 0 "$rc"
  put_file "$SYNC_DEB"; put_file "$SERVER_DEB"
  dpkg_wait rq sudo -n dpkg -i "$WORK_HOST/$(basename "$SYNC_DEB")" "$WORK_HOST/$(basename "$SERVER_DEB")" >/dev/null 2>&1; expect_rc "dpkg -i of both packages" 0 $?
}

step_refusals() {
  log "== refused calls and a host that is not ready"
  local empty="$WORK_LOCAL/empty.pem" priv="$WORK_LOCAL/private.pem"
  : >"$empty"; printf '%s\n' "$PRIVATE_KEY_HEADER" >"$priv"
  put_file "$TOKEN_KEY"; put_file "$empty"; put_file "$priv"
  capture inst; expect_rc "no key on a fresh host" "$CODE_USAGE" "$rc"
  capture inst --drop-data; expect_rc "--drop-data without --yes" "$CODE_USAGE" "$rc"
  capture inst --check --reset-passwords; expect_rc "--check with --reset-passwords" "$CODE_USAGE" "$rc"
  capture inst --token-public-key "$WORK_HOST/private.pem"; expect_rc "a private key as the key" "$CODE_USAGE" "$rc"
  capture inst --token-public-key "$WORK_HOST/empty.pem"; expect_rc "an empty file as the key" "$CODE_USAGE" "$rc"
  capture inst --check --token-public-key "$WORK_HOST/$(basename "$TOKEN_KEY")"; expect_rc "--check before the install" 1 "$rc"; expect_text "--check before the install" "missing:" "$out"
  step_no_credentials
}

with_config() { # $1 = sed script for the sync config, then the installer's arguments; the config is put back afterwards
  local keep="$WORK_HOST/sync-config.keep" edit="$1"; shift
  rq sudo -n cp -p "$INSTALLED_CONFIG" "$keep" && rq sudo -n sed -i "$edit" "$INSTALLED_CONFIG" || fail "cannot change $INSTALLED_CONFIG"
  capture inst "$@"
  rq sudo -n cp -p "$keep" "$INSTALLED_CONFIG" || fail "cannot restore $INSTALLED_CONFIG"
}

step_no_credentials() { # the host role gives credentials to every entry without a profile, so every bucket gets one that does not exist
  with_config "/^aws_profile = /d; s/^bucket = .*/&\naws_profile = \"$BAD_PROFILE\"/" --token-public-key "$WORK_HOST/$(basename "$TOKEN_KEY")"
  expect_rc "no profile gives AWS credentials" "$CODE_AWS" "$rc"
}

step_bad_profile() {
  log "== one profile of several without AWS credentials"
  with_config "0,/^aws_profile = .*/s//aws_profile = \"$BAD_PROFILE\"/"
  expect_rc "one profile without AWS credentials" 0 "$rc"
  expect_text "one profile without AWS credentials is named" "warning: aws profile $BAD_PROFILE: no credentials" "$out"
}

step_install() {
  log "== first install"
  capture host install; expect_rc "install" 0 "$rc"; expect_text "install: work was done" "created" "$out"
  wait_server
  expect_api "no token" "" "$STATUS_UNAUTHORIZED"
  expect_api "valid token" "$STATE_DIR/$TOKEN_FILE" "$STATUS_OK"
  capture inst --check; expect_rc "--check after the install" 0 "$rc"; expect_no_text "--check after the install" "missing:" "$out"
}

step_again() {
  log "== second install changes nothing"
  local before after
  before="$(unit_since "$SERVER_UNIT")"
  capture host install; expect_rc "second install" 0 "$rc"
  expect_no_text "second install: nothing created" "created" "$out"
  after="$(unit_since "$SERVER_UNIT")"
  expect_same "second install: the server was not restarted" "$before" "$after"
}

step_passwords() {
  log "== new database passwords"
  capture inst --reset-passwords; expect_rc "--reset-passwords" 0 "$rc"
  wait_server
  expect_api "no token after the reset" "" "$STATUS_UNAUTHORIZED"
  expect_api "valid token after the reset" "$STATE_DIR/$TOKEN_FILE" "$STATUS_OK"
}

step_key_swap() {
  log "== a different token key replaces the first"
  local new="$WORK_LOCAL/swap.pub"
  openssl genrsa -out "$WORK_LOCAL/swap.pem" "$KEY_BITS" >/dev/null 2>&1 && openssl rsa -in "$WORK_LOCAL/swap.pem" -pubout -out "$new" >/dev/null 2>&1 || fail "cannot create the second key pair"
  put_file "$new"
  capture inst --token-public-key "$WORK_HOST/swap.pub"; expect_rc "install of the second key" 0 "$rc"
  rq sudo -n cmp -s "$WORK_HOST/swap.pub" "$JWT_INSTALLED"; expect_rc "the installed key is the second key" 0 $?
  wait_server
  expect_api "token of the first key after the swap" "$STATE_DIR/$TOKEN_FILE" "$STATUS_UNAUTHORIZED"
  capture inst --token-public-key "$WORK_HOST/$(basename "$TOKEN_KEY")"; expect_rc "install of the first key again" 0 "$rc"
  wait_server
  expect_api "token of the first key restored" "$STATE_DIR/$TOKEN_FILE" "$STATUS_OK"
}

step_control() {
  log "== start, stop and restart of each target"
  local t units u
  for t in server sync all; do
    case "$t" in server) units="$SERVER_UNIT" ;; sync) units="$TIMER" ;; all) units="$SERVER_UNIT $TIMER" ;; esac
    capture host stop "$t"; expect_rc "stop $t" 0 "$rc"
    for u in $units; do expect_same "stop $t: $u" inactive "$(unit_state "$u")"; done
    capture host start "$t"; expect_rc "start $t" 0 "$rc"
    for u in $units; do expect_same "start $t: $u" active "$(unit_state "$u")"; done
    capture host restart "$t"; expect_rc "restart $t" 0 "$rc"
  done
  capture host restart nope; expect_rc "restart of an unknown target" "$CODE_USAGE" "$rc"
}

step_logs() {
  log "== logs"
  local t
  for t in server sync all; do capture host logs "$t" --lines "$LOG_LINES"; expect_rc "logs $t --lines $LOG_LINES" 0 "$rc"; done
  capture host logs server --lines 0; expect_rc "logs --lines 0" "$CODE_USAGE" "$rc"
  timeout -s INT "$FOLLOW_SECONDS" "$SCRIPT_DIR/catalog-host.sh" --env "$ENV_NAME" logs server --follow >/dev/null 2>&1; rc=$?
  case "$rc" in 0|124|130) pass "logs --follow ends on interrupt (exit $rc)" ;; *) fail "logs --follow: exit $rc" ;; esac
}

step_remove() {
  log "== remove data and packages"
  capture host purge --database; expect_rc "purge --database" 0 "$rc"
  rq_ok sudo -n test -e "$DATA_MARKER"; expect_rc "the data files are gone" 1 $?
  rq_ok dpkg-query -W "$PACKAGE_NAME"; expect_rc "the sync package is gone" 1 $?
  capture host purge; expect_rc "second purge" 0 "$rc"; expect_text "second purge: nothing left" "already removed" "$out"
}

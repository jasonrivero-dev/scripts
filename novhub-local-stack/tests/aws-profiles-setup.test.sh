#!/usr/bin/env bash
# Tests aws-profiles-setup.sh with a fake aws on PATH and a temporary HOME. Never touches the real ~/.aws.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../aws-profiles-setup.sh"
FAILS=0
PASSES=0

check() { # description, condition command...
  local d="$1"; shift
  if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi
}
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

new_env() {
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/bin" "$TMP/fake"
  FAKE="$TMP/fake"; export FAKE
  cat >"$TMP/bin/aws" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$FAKE/calls.log"
cfg="$HOME/.aws/config"
prof_of() { while [ "$#" -gt 0 ]; do [ "$1" = "--profile" ] && { echo "$2"; return; }; shift; done; }
val() { awk -v h="[profile $1]" -v k="$2" '$0==h{i=1;next} /^\[/{i=0} i&&$0~"^"k" *="{sub(/^[^=]*= */,"");print;exit}' "$cfg"; }
case "$1 $2" in
  "--version "*) echo "aws-cli/2.15.0 Python/3.11 Linux" ;;
  "sso login") touch "$FAKE/logged_in"; exit "$(cat "$FAKE/login_rc" 2>/dev/null || echo 0)" ;;
  "sts get-caller-identity")
    p="$(prof_of "$@")"; acct="$(val "$p" sso_account_id)"; role="$(val "$p" sso_role_name)"; sess="$(val "$p" sso_session)"
    if [ -z "$sess" ]; then
      [ -f "$FAKE/legacy_expired" ] && { echo "Error loading SSO Token: expired" >&2; exit 255; }
      echo "${acct:-111111111111}"; exit 0
    fi
    if [ -f "$FAKE/need_login" ] && [ ! -f "$FAKE/logged_in" ]; then echo "Error when retrieving token from sso: Token has expired" >&2; exit 255; fi
    if ! grep -qxF "$acct|$role" "$FAKE/allow" 2>/dev/null && ! grep -qxF "$acct|*" "$FAKE/allow" 2>/dev/null; then
      echo "An error occurred (ForbiddenException) when calling GetRoleCredentials: No access" >&2; exit 255; fi
    [ -f "$FAKE/account.$p" ] && { cat "$FAKE/account.$p"; exit 0; }
    echo "$acct" ;;
  "s3api list-buckets")
    p="$(prof_of "$@")"
    [ -f "$FAKE/s3deny.$p" ] && { echo "An error occurred (AccessDenied) when calling the ListBuckets operation" >&2; exit 254; }
    echo 3 ;;
  *) echo "unexpected: $*" >&2; exit 99 ;;
esac
SHIM
  chmod +x "$TMP/bin/aws"
  export PATH="$TMP/bin:$PATH"
  cat >"$TMP/table.conf" <<'CONF'
SSO_SESSION=novarc
SSO_START_URL=https://example.invalid/start/#
SSO_REGION=us-west-2
DEFAULT_REGION=us-west-2
PROFILE=old-one|111111111111|AdministratorAccess,ReadOnlyAccess
PROFILE=alpha|222222222222|AdministratorAccess,ReadOnlyAccess
PROFILE=beta|333333333333|AdministratorAccess,ReadOnlyAccess
CONF
  printf '%s\n' "222222222222|AdministratorAccess" "333333333333|AdministratorAccess" >"$FAKE/allow"
  mkdir -p "$HOME/.aws"
  chmod 755 "$HOME/.aws"
  cat >"$HOME/.aws/config" <<'EXIST'
[profile old-one]
sso_start_url = https://example.invalid/start/#
sso_region = us-west-2
sso_account_id = 111111111111
sso_role_name = AdministratorAccess
region = us-west-2
EXIST
  chmod 644 "$HOME/.aws/config"
}
run() { bash "$SCRIPT" --config "$TMP/table.conf" "$@" >"$TMP/out" 2>&1; RC=$?; }
cfg() { echo "$HOME/.aws/config"; }

# 1 fresh: blocks written, modes fixed, backup made once, login runs, all ok
new_env; touch "$FAKE/need_login"
cp "$(cfg)" "$TMP/orig.config"
run
check "fresh: exit 0" test "$RC" -eq 0
check "fresh: dir mode 700" test "$(stat -c %a "$HOME/.aws")" = 700
check "fresh: config mode 600" test "$(stat -c %a "$(cfg)")" = 600
check "fresh: sso-session written" has "[sso-session novarc]" "$(cfg)"
check "fresh: alpha written" has "[profile alpha]" "$(cfg)"
check "fresh: beta written" has "[profile beta]" "$(cfg)"
check "fresh: existing profile text unchanged" has "sso_role_name = AdministratorAccess" "$(cfg)"
check "fresh: one backup" test "$(ls "$HOME/.aws" | grep -c '^config.bak-')" -eq 1
check "fresh: backup equals original" cmp -s "$TMP/orig.config" "$HOME/.aws/config.bak-"*
check "fresh: one login only" test "$(grep -c '^sso login' "$FAKE/calls.log")" -eq 1
check "fresh: no leftover temp file" test -z "$(ls "$HOME/.aws" | grep 'config.tmp' || true)"
check "fresh: summary ok" has "all 3 profile(s) ok" "$TMP/out"
check "fresh: old-one not logged in by script" hasnt "sso login --profile" "$FAKE/calls.log"

# 2 rerun: nothing changes, no new backup, no login
cp "$(cfg)" "$TMP/after1.config"
run
check "rerun: exit 0" test "$RC" -eq 0
check "rerun: config identical" cmp -s "$TMP/after1.config" "$(cfg)"
check "rerun: still one backup" test "$(ls "$HOME/.aws" | grep -c '^config.bak-')" -eq 1
check "rerun: already messages" has "already present: alpha" "$TMP/out"
check "rerun: no created in blocks" hasnt "created: alpha" "$TMP/out"

# 3 role fallback: only ReadOnlyAccess allowed for beta
new_env; touch "$FAKE/logged_in"
printf '%s\n' "222222222222|AdministratorAccess" "333333333333|ReadOnlyAccess" >"$FAKE/allow"
run
check "fallback: exit 0" test "$RC" -eq 0
check "fallback: role switched" has "sso_role_name = ReadOnlyAccess" "$(cfg)"
check "fallback: said so" has "falling back to ReadOnlyAccess" "$TMP/out"
check "fallback: table shows role" has "ReadOnlyAccess" "$TMP/out"

# 4 no role works
new_env; touch "$FAKE/logged_in"
printf '%s\n' "222222222222|AdministratorAccess" >"$FAKE/allow"
run
check "no role: exit 1" test "$RC" -eq 1
check "no role: status" has "role unavailable (tried AdministratorAccess,ReadOnlyAccess)" "$TMP/out"

# 5 wrong account
new_env; touch "$FAKE/logged_in"; echo 999999999999 >"$FAKE/account.alpha"
run
check "wrong account: exit 1" test "$RC" -eq 1
check "wrong account: status" has "wrong account (got 999999999999)" "$TMP/out"

# 6 s3 denied is reported, not fatal
new_env; touch "$FAKE/logged_in"; touch "$FAKE/s3deny.alpha"
run
check "s3 denied: exit 0" test "$RC" -eq 0
check "s3 denied: reported" has "denied" "$TMP/out"

# 7 login fails
new_env; touch "$FAKE/need_login"; echo 1 >"$FAKE/login_rc"
run
check "login fail: exit 1" test "$RC" -eq 1
check "login fail: status" has "login failed" "$TMP/out"
check "login fail: login tried once" test "$(grep -c '^sso login' "$FAKE/calls.log")" -eq 1

# 8 existing profile expired: left alone, command printed, no login for it
new_env; touch "$FAKE/logged_in" "$FAKE/legacy_expired"
run
check "legacy expired: exit 1" test "$RC" -eq 1
check "legacy expired: prints command" has "aws sso login --profile old-one" "$TMP/out"
check "legacy expired: no login call for it" hasnt "sso login" "$FAKE/calls.log"

# 9 existing sso-session with a different URL stops, config untouched
new_env
printf '\n[sso-session novarc]\nsso_start_url = https://other.invalid/start\n' >>"$(cfg)"
cp "$(cfg)" "$TMP/before.config"
run
check "url mismatch: exit 1" test "$RC" -eq 1
check "url mismatch: config unchanged" cmp -s "$TMP/before.config" "$(cfg)"

# 10 --only and a bad name
new_env; touch "$FAKE/logged_in"
run --only alpha
check "only: alpha written" has "[profile alpha]" "$(cfg)"
check "only: beta not written" hasnt "[profile beta]" "$(cfg)"
run --only nope
check "only: unknown name exit 2" test "$RC" -eq 2

# 11 help
new_env
bash "$SCRIPT" --help >"$TMP/out" 2>&1; RC=$?
check "help: exit 0" test "$RC" -eq 0
check "help: mentions usage" has "Usage:" "$TMP/out"

echo "passed=$PASSES failed=$FAILS"
[ "$FAILS" -eq 0 ]

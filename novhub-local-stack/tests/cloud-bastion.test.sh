#!/usr/bin/env bash
# Tests resolve_bastion (dev stays on cat-dev) and cloud-bastion-key.sh with a fake aws, a copied script tree and a temporary key path.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
REAL_FUNCTIONS="$ROOT/../bashrc/.functions"
FAILS=0
PASSES=0

check() { # description, condition command...
  local d="$1"; shift
  if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi
}
has() { grep -qF -- "$1" "$2"; }
eq() { [ "$1" = "$2" ]; }

resolve() { # functions file, env -> "name host key user id"
  ( BASTION_FUNCTIONS="$1"; source "$ROOT/lib/common.sh" >/dev/null 2>&1
    resolve_bastion "$2" >/dev/null 2>&1 || { echo "FAILED"; exit 0; }
    echo "$BASTION_NAME $BASTION_HOST $BASTION_KEY $BASTION_USER $BASTION_INSTANCE_ID" )
}

DEV_HOST="$(sed -n 's/^CAT_DEV_BASTION_HOST="\(.*\)"/\1/p' "$REAL_FUNCTIONS")"
DEV_KEY_RAW="$(sed -n 's/^CAT_DEV_BASTION_KEY="\(.*\)"/\1/p' "$REAL_FUNCTIONS")"
DEV_KEY="${DEV_KEY_RAW/\$HOME/$HOME}"
check "dev resolves to the cat-dev host, key and user" eq "$(resolve "$REAL_FUNCTIONS" dev)" "cat-dev $DEV_HOST $DEV_KEY ec2-user "
check "test resolves to novai-test" eq "$(resolve "$REAL_FUNCTIONS" test | cut -d' ' -f1)" "novai-test"
check "prod resolves to novai-prod via SSM, no host/key" eq "$(resolve "$REAL_FUNCTIONS" prod)" "novai-prod   ec2-user i-0a4a14ba10abb7aa1"
check "unknown env is refused" eq "$(resolve "$REAL_FUNCTIONS" staging)" "FAILED"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
printf 'NOVAI_TEST_BASTION_HOST=""\nNOVAI_TEST_BASTION_KEY="/k"\n' >"$TMP/empty.functions"
check "test with an empty host is refused" eq "$(resolve "$TMP/empty.functions" test)" "FAILED"
printf 'NOVAI_PROD_BASTION_INSTANCE_ID="i-fake"\n' >"$TMP/no-profile.functions"
check "prod SSM bastion with no profile/region is refused" eq "$(resolve "$TMP/no-profile.functions" prod)" "FAILED"

TREE="$TMP/tree"; mkdir -p "$TREE/novhub-local-stack" "$TREE/lib" "$TMP/bin" "$TMP/fake"
cp -r "$ROOT/lib" "$ROOT/steps" "$ROOT/cloud-bastion-key.sh" "$ROOT/cloud-env.env.example" "$TREE/novhub-local-stack/"
cp "$ROOT/../lib/dev-log-lib" "$TREE/lib/"
printf 'TEST_AWS_REGION=us-west-2\nTEST_AWS_PROFILE=fake-profile\n' >"$TREE/novhub-local-stack/cloud-env.env"
printf 'NOVAI_TEST_BASTION_HOST="1.2.3.4"\nNOVAI_TEST_BASTION_KEY="%s/key"\nNOVAI_TEST_BASTION_USER="ec2-user"\nNOVAI_TEST_BASTION_INSTANCE_ID="i-fake"\n' "$TMP" >"$TMP/test.functions"
cat >"$TMP/bin/aws" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$FAKE/calls.log"
case "$3 $4" in
  *"send-command"*|"ssm send-command") echo "cmd-1" ;;
esac
case "$*" in
  *"get-command-invocation"*"StandardOutputContent"*) echo "created" ;;
  *"ssm wait"*) exit "$(cat "$FAKE/wait_rc" 2>/dev/null || echo 0)" ;;
esac
SHIM
chmod +x "$TMP/bin/aws"
export FAKE="$TMP/fake" PATH="$TMP/bin:$PATH" BASTION_FUNCTIONS="$TMP/test.functions"
RUN="$TREE/novhub-local-stack/cloud-bastion-key.sh"

check "dev env is refused" bash -c "! $RUN --env dev >/dev/null 2>&1"
out1="$("$RUN" --env test 2>&1)"
check "first run creates the key" has "created: $TMP/key" <(echo "$out1")
check "private key is mode 600" eq "$(stat -c %a "$TMP/key")" "600"
check "public key file exists" test -f "$TMP/key.pub"
check "send-command targets the instance" has "ssm send-command --instance-ids i-fake" "$FAKE/calls.log"
check "send-command uses the env profile" has "--profile fake-profile" "$FAKE/calls.log"
check "send-command carries the public key" has "$(cut -d' ' -f2 "$TMP/key.pub")" "$FAKE/calls.log"
check "private key is never sent" bash -c "! grep -qF 'PRIVATE KEY' '$FAKE/calls.log'"
out2="$("$RUN" --env test 2>&1)"
check "second run reports the key already exists" has "already exists: $TMP/key" <(echo "$out2")
echo 1 >"$FAKE/wait_rc"
check "a failed SSM command exits non-zero" bash -c "! $RUN --env test >/dev/null 2>&1"

echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

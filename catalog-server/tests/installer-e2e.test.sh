#!/usr/bin/env bash
# Tests installer-preflight.sh and the refusals of installer-e2e.sh with a fake ssh on a private PATH. Never contacts a real host.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; H="$TMP/host"; R="$TMP/repo"; export FAKE H
mkdir -p "$R/lib" "$R/catalog-server/lib" "$BIN" "$FAKE" "$H" "$TMP/state" "$TMP/catalog/target/debian"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/catalog-host.sh" "$SRC/catalog-host.conf" "$SRC/cat-ctl.conf" "$SRC/api.conf" "$SRC/database.conf" "$SRC/aws-cli-team.pub" "$SRC/installer-e2e.conf" "$SRC/installer-preflight.sh" "$SRC/installer-e2e.sh" "$R/catalog-server/"
cp "$SRC"/lib/host-*.sh "$SRC"/lib/installer-e2e-*.sh "$SRC/lib/dpkg-wait.sh" "$SRC/lib/deb-content.sh" "$SRC/lib/web-conf.sh" "$R/catalog-server/lib/"
mkdir -p "$R/catalog-server/web-test/package"; cp "$SRC/web-test/package/package.conf" "$R/catalog-server/web-test/package/"
S="$R/catalog-server"; C="$S/catalog-host.conf"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp basename wc tee test true timeout ls find tail chmod cmp openssl; do ln -s "$(type -P "$t")" "$BIN/$t"; done
cat >"$BIN/ssh" <<'X'
#!/bin/bash
echo "ssh $*" >>"$FAKE/calls.log"
while [ "${1:-}" = -o ]; do shift 2; done
shift
[ -e "$FAKE/ssh.down" ] && exit 255
cmd="${*//\/etc\/os-release/$H/os-release}"
bash -c "$cmd"
X
cat >"$BIN/sudo" <<'X'
#!/bin/bash
[ -e "$H/nosudo" ] && exit 1
while [ $# -gt 0 ]; do case "$1" in -n) shift ;; -u) shift 2 ;; *) break ;; esac; done
exec "$@"
X
chmod +x "$BIN/ssh" "$BIN/sudo"

run() { local p="$1"; shift; PATH="$BIN" "$S/$p" "$@" >"$TMP/out" 2>&1 </dev/null; echo $? >"$TMP/rc"; }
rc_is() { [ "$(cat "$TMP/rc")" = "$1" ]; }
reset() {
  rm -rf "$FAKE" "$H"; mkdir -p "$FAKE" "$H"
  cp "$SRC/catalog-host.conf" "$C"
  sed -i "s#^HOST=dev|.*#HOST=dev|dev-host|ssh|ubuntu|us-west-2#; s#^PROFILE=\(dev|[a-z0-9-]*\)|\$#PROFILE=\1|arn:aws:iam::000000000000:role/test#" "$C"
  cp "$SRC/cat-ctl.conf" "$S/cat-ctl.conf"; sed -i "s#^CATALOG_REPO=.*#CATALOG_REPO=$TMP/catalog#" "$S/cat-ctl.conf"
  cp "$SRC/api.conf" "$S/api.conf"; sed -i "s#^STATE_DIR=.*#STATE_DIR=$TMP/state#" "$S/api.conf"
  rm -f "$TMP/catalog/target/debian"/*.deb "$TMP/state"/*
  touch "$TMP/catalog/target/debian/novarc-catalog-sync_1.0.0_amd64.deb" "$TMP/catalog/target/debian/novarc-catalog-server_1.0.0-1_amd64.deb"
  printf -- '-----BEGIN PUBLIC KEY-----\nX\n-----END PUBLIC KEY-----\n' >"$TMP/state/jwt-public.pem"
  printf 'private\n' >"$TMP/state/jwt-private.pem"; printf 'token\n' >"$TMP/state/test-token.jwt"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$H/os-release"
}

check "bash -n installer-preflight.sh" bash -n "$SRC/installer-preflight.sh"
check "bash -n installer-e2e.sh" bash -n "$SRC/installer-e2e.sh"
check "bash -n installer-e2e-steps.sh" bash -n "$SRC/lib/installer-e2e-steps.sh"

reset; run installer-preflight.sh --help
check "preflight --help exits 0 and prints Usage" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q Usage '$TMP/out'"
reset; run installer-e2e.sh -h
check "e2e -h exits 0, says it wipes the host" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'wipes the catalog data' '$TMP/out'"
reset; run installer-e2e.sh --frob
check "e2e: unknown option exits 2" rc_is 2
run installer-preflight.sh --env
check "preflight: --env without a name exits 2" rc_is 2

reset; run installer-preflight.sh
check "preflight on a ready host exits 0" rc_is 0
check "preflight: nothing reported missing" bash -c "! grep -q missing '$TMP/out'"
check "preflight: lists host system, sudo, packages, keys, ARNs" bash -c "grep -q 'ok host system ubuntu 24.04' '$TMP/out' && grep -q 'ok passwordless sudo for ubuntu' '$TMP/out' && grep -q 'ok local package file novarc-catalog-server' '$TMP/out' && grep -q 'ok test token' '$TMP/out' && grep -q 'ok role ARNs of dev' '$TMP/out'"
reset; rm -f "$TMP/catalog/target/debian"/*.deb; run installer-preflight.sh
check "preflight: a missing package file exits 1 with the build command" bash -c "grep -qF 'missing local package file novarc-catalog-sync (build it with: ./cat-ctl.sh build --deb)' '$TMP/out' && [ \"\$(cat '$TMP/rc')\" = 1 ]"
reset; printf -- '-----BEGIN PRIVATE KEY-----\nX\n' >"$TMP/state/jwt-public.pem"; run installer-preflight.sh
check "preflight: a private key as the public key is missing" has "missing token public key" "$TMP/out"
reset; rm -f "$TMP/state/test-token.jwt"; run installer-preflight.sh
check "preflight: no test token is missing" has "missing test token" "$TMP/out"
reset; sed -i 's#^\(PROFILE=dev|ota3-dev\)|.*#\1|#' "$C"; run installer-preflight.sh
check "preflight: an empty role ARN is reported" bash -c "grep -q 'has no role ARN' '$TMP/out' && [ \"\$(cat '$TMP/rc')\" = 1 ]"
reset; touch "$H/nosudo"; run installer-preflight.sh
check "preflight: no passwordless sudo is missing" has "missing passwordless sudo for ubuntu" "$TMP/out"
reset; printf 'ID=ubuntu\nVERSION_ID="22.04"\n' >"$H/os-release"; run installer-preflight.sh
check "preflight: another system version is missing" has "missing host system ubuntu 24.04" "$TMP/out"
reset; touch "$FAKE/ssh.down"; run installer-preflight.sh
check "preflight: an unreachable host exits 1 naming it" bash -c "grep -q 'cannot reach dev-host' '$TMP/out' && [ \"\$(cat '$TMP/rc')\" = 1 ]"
reset; run installer-preflight.sh
check "preflight changes nothing: every ssh call is a read" bash -c "! grep -E 'rm |install |dpkg|mkdir' '$FAKE/calls.log'"

reset; run installer-e2e.sh --env prod
check "e2e: an environment outside ALLOWED_ENVS is refused before any host call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -q 'not in ALLOWED_ENVS' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
reset; rm -f "$TMP/catalog/target/debian"/*.deb; run installer-e2e.sh
check "e2e: a failed preflight stops with exit 1 and no change on the host" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -q 'preflight failed: nothing was changed' '$TMP/out' && ! grep -qE 'purge|dpkg|mktemp|catalog-install' '$FAKE/calls.log'"

steps_test() { ( set +e; source "$S/lib/installer-e2e-common.sh"; source "$S/lib/installer-e2e-steps.sh"; e2e_load; INSTALLED_CONFIG="$H/catalog-sync.toml"; WORK_HOST="$H"; TOKEN_KEY="$TMP/state/jwt-public.pem"; PATH="$BIN"; "$@" ) >"$TMP/out" 2>&1 </dev/null; }
reset; SCRIPT_DIR="$S"
sync_cfg() { printf '[database]\nx = 1\n\n[[sources]]\nkey = "a"\nbucket = "b1"\n\n[[sources]]\nkey = "b"\nbucket = "b2"\n' >"$H/catalog-sync.toml"; cp "$H/catalog-sync.toml" "$TMP/sync.want"; }
fake_installer() { printf '#!/bin/bash\n. /dev/null\nn="$(sed -n "s/^aws_profile = \\"\\(.*\\)\\"/\\1/p" "%s")"\n[ -z "$n" ] || { echo "error: P3: aws profile $n: no credentials" >&2; exit %s; }\n' "$H/catalog-sync.toml" "$1" >"$H/inst"; chmod +x "$H/inst"; }
sync_cfg; steps_test add_bad_profile
check "bad profile: added once, before the first bucket" bash -c "[ \$(grep -c '^aws_profile = \"catalog-e2e-none\"' '$H/catalog-sync.toml') = 1 ] && [ \$(grep -n '^aws_profile' '$H/catalog-sync.toml' | cut -d: -f1) = 6 ]"
no_creds() { INSTALLER="$H/inst"; step_no_credentials; }
sync_cfg; fake_installer 11; steps_test no_creds
check "no credentials: exit 11 naming the profile passes" bash -c "[ \$(grep -c 'pass: a profile without AWS credentials' '$TMP/out') = 2 ]"
check "no credentials: the sync config is put back" cmp -s "$H/catalog-sync.toml" "$TMP/sync.want"
sync_cfg; fake_installer 1; steps_test no_creds
check "no credentials: another exit code fails and the config is still put back" bash -c "grep -q 'expected exit 11, got 1' '$TMP/out' && cmp -s '$H/catalog-sync.toml' '$TMP/sync.want'"

echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

#!/usr/bin/env bash
# Tests local-install.sh with a fake sudo and a fake installer on a private PATH. Installs nothing.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; R="$TMP/repo"; export FAKE
mkdir -p "$R/lib" "$R/catalog-server/lib" "$BIN" "$FAKE" "$TMP/state"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/local-install.sh" "$SRC/cat-ctl.conf" "$SRC/database.conf" "$SRC/api.conf" "$SRC/catalog-host.conf" "$R/catalog-server/"
cp "$SRC/lib/common.sh" "$R/catalog-server/lib/"
S="$R/catalog-server/local-install.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp basename wc tee test true ls; do ln -s "$(type -P "$t")" "$BIN/$t"; done
cat >"$BIN/sudo" <<'X'
#!/bin/bash
echo "sudo $*" >>"$FAKE/calls.log"
exec "$@"
X
cat >"$TMP/installer" <<'X'
#!/bin/bash
echo "installer $*" >>"$FAKE/calls.log"
echo "created: fake phase"
exit "$(cat "$FAKE/installer.rc" 2>/dev/null || echo 0)"
X
chmod +x "$BIN/sudo" "$TMP/installer"

run() { PATH="$BIN" "$S" "$@" >"$TMP/out" 2>&1 </dev/null; echo $? >"$TMP/rc"; }
rc_is() { [ "$(cat "$TMP/rc")" = "$1" ]; }
reset() {
  rm -rf "$FAKE"; mkdir -p "$FAKE"
  cp "$SRC/catalog-host.conf" "$R/catalog-server/catalog-host.conf"; sed -i "s#^INSTALLER=.*#INSTALLER=$TMP/installer#" "$R/catalog-server/catalog-host.conf"
  cp "$SRC/cat-ctl.conf" "$R/catalog-server/cat-ctl.conf"
  cp "$SRC/api.conf" "$R/catalog-server/api.conf"; sed -i "s#^STATE_DIR=.*#STATE_DIR=$TMP/state#" "$R/catalog-server/api.conf"
  printf -- '-----BEGIN PUBLIC KEY-----\nX\n-----END PUBLIC KEY-----\n' >"$TMP/state/jwt-public.pem"
}

check "bash -n local-install.sh" bash -n "$SRC/local-install.sh"
reset; run --help
check "--help exits 0 and prints Usage" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q Usage '$TMP/out'"
run --frob
check "unknown option exits 2" rc_is 2

reset; run
check "runs the installer once with the key, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && [ \"\$(grep -c '^installer' '$FAKE/calls.log')\" = 1 ] && grep -qF 'installer --token-public-key $TMP/state/jwt-public.pem --https-localhost' '$FAKE/calls.log'"
check "shows the installer's lines" has "created: fake phase" "$TMP/out"
check "runs the installer through sudo" has "sudo $TMP/installer" "$FAKE/calls.log"
reset; run --check
check "--check is passed to the installer, with the HTTPS option" has "--https-localhost --check" "$FAKE/calls.log"
for c in 1 2 3 11; do reset; echo "$c" >"$FAKE/installer.rc"; run; check "the installer's exit code $c is returned" rc_is "$c"; done

reset; rm -f "$TMP/installer.keep"; mv "$TMP/installer" "$TMP/installer.keep"; run
check "no installer: exit 1 and says to install the packages" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -q 'install the packages first' '$TMP/out'"
mv "$TMP/installer.keep" "$TMP/installer"
reset; rm -f "$TMP/state/jwt-public.pem"; run
check "no key: exit 1, installer not run" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -q 'run ./api-keys.sh' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
reset; printf -- '-----BEGIN PRIVATE KEY-----\nX\n' >"$TMP/state/jwt-public.pem"; run
check "a private key is refused before the installer runs" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -q 'holds a private key' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"

echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

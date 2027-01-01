#!/usr/bin/env bash
# Tests web-test/web-test.sh with fake dart, flutter, curl and api-token.sh on a private PATH and a private HOME. Never builds, never starts a real server.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
LISTENERS=()
trap 'kill "${LISTENERS[@]}" 2>/dev/null; rm -rf "${TMP:?}"' EXIT
export HOME="$TMP/home" TMPDIR="$TMP/mk"
BIN="$TMP/bin"; FAKE="$TMP/fake"; export FAKE
R="$TMP/repo"; CAT="$R/catalog-server"; WT="$CAT/web-test"; ST="$HOME/.config/novarc-catalog-api"
SECRET="SECRET-TOKEN-VALUE-1234"
mkdir -p "$BIN" "$FAKE" "$HOME" "$TMPDIR" "$R/lib"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
for t in bash sh env id grep sed awk sort head tail tr cut printf cat dirname readlink mkdir rm mktemp date touch cp chmod mv stat basename ls wc find sleep python3 test; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
cat >"$BIN/dart" <<'X'
#!/bin/bash
echo "dart $*" >>"$FAKE/calls.log"
[ "$1" = run ] && printf '%s\n' "$@" >"$FAKE/run.args"
exit 0
X
cat >"$BIN/flutter" <<'X'
#!/bin/bash
echo "flutter $*" >>"$FAKE/calls.log"
case "$1 $2" in
  "build web") mkdir -p build/web && echo '<html>' >build/web/index.html ;;
  "config --list") [ -f "$FAKE/web_off" ] && echo "enable-web: false" || echo "enable-web: true" ;;
esac
exit 0
X
cat >"$BIN/curl" <<'X'
#!/bin/bash
echo "$*" >>"$FAKE/curl.log"
[ -f "$FAKE/http_code" ] || { printf 000; exit 60; }
cat "$FAKE/http_code"
X
chmod +x "$BIN/dart" "$BIN/flutter" "$BIN/curl"
export PATH="$BIN"

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
listen() { python3 -c 'import socket,sys,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(("127.0.0.1",int(sys.argv[1]))); s.listen(5); time.sleep(300)' "$1" & LISTENERS+=("$!"); sleep 0.4; }

setup() {
  rm -rf "$R/catalog-server" "$FAKE"/* "$ST"; mkdir -p "$CAT" "$WT/server/bin" "$WT/app/lib" "$WT/app/web" "$ST"
  cp "$SRC"/{api-lib.sh,api.conf,database.conf,cat-ctl.conf,protected-lib.sh} "$CAT/"
  cp "$SRC/web-test/web-test.sh" "$SRC/web-test/web-test.conf" "$WT/"; mkdir -p "$WT/package"; echo WEB_BASE_VERSION=2.3.4-rc5 >"$WT/package/package.conf"
  printf 'name: x\n' >"$WT/server/pubspec.yaml"; printf 'name: y\n' >"$WT/app/pubspec.yaml"
  sleep 0.05; touch "$WT/server/pubspec.lock" "$WT/app/pubspec.lock"
  cat >"$CAT/api-token.sh" <<'X'
#!/bin/bash
[ -f "$FAKE/token_ok" ]
X
  chmod +x "$CAT/api-token.sh"
  WEB_PORT="$(free_port)"
  sed -i "s|^WEB_BIND=.*|WEB_BIND=127.0.0.1:$WEB_PORT|" "$WT/web-test.conf"
  printf '%s' "$SECRET" >"$ST/test-token.jwt"; chmod 600 "$ST/test-token.jwt"; chmod 700 "$ST"
  printf '%s' "$SECRET" >"$ST/cloud-token.jwt"; chmod 600 "$ST/cloud-token.jwt"
  touch "$FAKE/token_ok"; printf 401 >"$FAKE/http_code"
  mkdir -p "$WT/app/build/web"; echo '<html>' >"$WT/app/build/web/index.html"
}
wt() { "$WT/web-test.sh" "$@" >"$TMP/out" 2>&1; echo $? >"$TMP/rc"; }
rc_is() { [ "$(cat "$TMP/rc")" = "$1" ]; }
out_has() { has "$1" "$TMP/out"; }
cloud_url() { sed -i "s|^ENDPOINT_cloud_URL=.*|ENDPOINT_cloud_URL=$1|" "$WT/web-test.conf"; }

setup
wt --help;                       check "--help exits 0 and prints usage" rc_is 0; check "--help text" out_has "Usage: web-test.sh build"
wt --bogus;                      check "an unknown option exits 2" rc_is 2
wt;                              check "no command exits 2" rc_is 2
wt build run;                    check "two commands exit 2" rc_is 2
wt --check --endpoint bogus;     check "--endpoint bogus exits 2" rc_is 2; check "--endpoint bogus message" out_has "unknown endpoint: bogus"
wt --check --endpoint cloud;     check "an empty cloud address exits 1" rc_is 1; check "empty cloud address message" out_has "endpoint cloud: no address set in web-test.conf"

cloud_url http://example.com
wt --check --endpoint cloud;     check "an http address is refused" rc_is 1
check "http message matches the server" out_has "endpoint address must be https"
sed -i "s|^ENDPOINT_local_URL=.*|ENDPOINT_local_URL=http://127.0.0.1:8480|" "$WT/web-test.conf"
wt --check;                      check "http on this machine is refused too" rc_is 1; check "http on this machine: message" out_has "endpoint address must be https"
check "nothing is sent to an http address" test ! -e "$FAKE/curl.log"
sed -i "s|^ENDPOINT_local_URL=.*|ENDPOINT_local_URL=|" "$WT/web-test.conf"
cloud_url https://user:pw@catalog.example.com
wt --check --endpoint cloud;     check "an address with a user name is refused" out_has "endpoint address must not hold a user name or password"
cloud_url https://catalog.example.com/api
wt --check --endpoint cloud;     check "an address with a path is refused" out_has "endpoint address must have no path other than /"
cloud_url "https://catalog.example.com/?a=1"
wt --check --endpoint cloud;     check "an address with a query is refused" out_has "endpoint address must have no query or fragment"

cloud_url https://catalog.example.com
chmod 644 "$ST/cloud-token.jwt"
wt --check --endpoint cloud;     check "a token file with the wrong mode is refused" out_has "token file must have mode 600"
rm "$ST/cloud-token.jwt"
wt --check --endpoint cloud;     check "a missing token file is reported" out_has "token file is missing: $ST/cloud-token.jwt"
printf '%s' "$SECRET" >"$ST/cloud-token.jwt"; chmod 600 "$ST/cloud-token.jwt"
wt --check --endpoint cloud;     check "a good cloud endpoint passes" rc_is 0; check "check says flutter can build" out_has "flutter build web: can run here"
touch "$FAKE/web_off"
wt --check --endpoint cloud;     check "web support off is reported" out_has "web support is off"
rm "$FAKE/web_off"

setup
wt --check;                      check "local passes with the catalog up, a valid token and a built page" rc_is 0
rm "$FAKE/token_ok"
wt --check;                      check "an invalid local token names api-token.sh" out_has "run api-token.sh"
touch "$FAKE/token_ok"
check "the local address is that of the installed catalog" out_has "endpoint local: address https://localhost"
check "the catalog is asked over https only, without a token" bash -c "grep -q -- '--proto =https .*https://localhost/bundle-versions' '$FAKE/curl.log' && ! grep -qiE 'authorization|$SECRET|-k|insecure' '$FAKE/curl.log'"
printf 502 >"$FAKE/http_code"
wt --check;                      check "a stopped catalog behind the front is refused" rc_is 1; check "a stopped catalog names cat-ctl.sh" out_has "run cat-ctl.sh status all"
rm "$FAKE/http_code"
wt run;                          check "no answer or an untrusted certificate stops the start" rc_is 1; check "the server was not started" test ! -e "$FAKE/run.args"
printf 401 >"$FAKE/http_code"
listen "$WEB_PORT"
wt --check;                      check "a busy web port is reported" out_has "something already listens on 127.0.0.1:$WEB_PORT"
rm -rf "$WT/app/build"
wt --check;                      check "a missing build is reported with the script to run" out_has "run web-test.sh build"

setup
wt build;                        check "build exits 0" rc_is 0
rm -rf "$WT/app/build"; : >"$FAKE/calls.log"; rm -f "$WT/server/pubspec.lock" "$WT/app/pubspec.lock"
wt build;                        check "build creates the pub get results and the build" rc_is 0
check "build ran dart pub get, flutter pub get and flutter build web" bash -c "grep -q 'dart pub get' '$FAKE/calls.log' && grep -q 'flutter pub get' '$FAKE/calls.log' && grep -q 'flutter build web' '$FAKE/calls.log'"
check "build prints created" out_has "flutter build web: created"
: >"$FAKE/calls.log"
wt build;                        check "a second build exits 0" rc_is 0
check "a second build changes nothing" bash -c "[ ! -s '$FAKE/calls.log' ]"
check "a second build says already" out_has "flutter build web: already built"
sleep 0.05; touch "$WT/app/lib/main.dart"
wt build;                        check "a newer page source rebuilds" out_has "flutter build web: created"

setup
wt run;                          check "run exits 0 through the fake dart" rc_is 0
A="$FAKE/run.args"
check "run starts the server script" has "bin/server.dart" "$A"
check "run passes the endpoint name" has "--endpoint-name" "$A"
check "run passes the local API address" has "https://localhost" "$A"
check "run passes the token file path" has "$ST/test-token.jwt" "$A"
check "run passes the bind" has "127.0.0.1:$WEB_PORT" "$A"
check "run passes the version of package.conf" bash -c "grep -qx -- --app-version '$A' && grep -qx 2.3.4-rc5 '$A'"
check "run passes the limits" bash -c "grep -qx 65536 '$A' && grep -qx 262144 '$A' && grep -qx 10 '$A'"
check "no argument is the token" hasnt "$SECRET" "$A"
check "the screen output has no token" hasnt "$SECRET" "$TMP/out"

setup
cloud_url https://catalog.example.com
wt run --endpoint cloud;         check "run with the cloud endpoint needs no local API" rc_is 0
check "run passes the cloud address" has "https://catalog.example.com" "$FAKE/run.args"
check "run passes the cloud token file" has "$ST/cloud-token.jwt" "$FAKE/run.args"

echo "---"; echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

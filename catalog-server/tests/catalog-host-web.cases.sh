# shellcheck shell=bash
# The web test app on the host: cases sourced by catalog-host.test.sh, which owns the fakes and the counters.

ok() { check "$1" bash -c "[ \"\$(cat '$TMP/rc')\" = $2 ]"; }
web_host() { inst_host; web_on; }
no_token_shown() { ! grep -rq SECRETTOKEN "$TMP/out" "$FAKE"; }

web_host; run install
ok "web install: exit 0" 0
check "web install: the installer gets --https-localhost" bash -c "grep -q 'catalog-install --token-public-key .*token.pub --https-localhost' '$FAKE/installer.log'"
check "web install: app package installed, after the installer" bash -c "grep -qF 'package novarc-catalog-web-test: installed 1.0.0+aaa (created)' '$TMP/out' && [ \$(grep -n 'fake installer ran' '$TMP/out' | cut -d: -f1) -lt \$(grep -n 'web-test: installed' '$TMP/out' | cut -d: -f1) ]"
check "web install: token signed for 12 hours under the env's own name" has "api-token --name host-dev --ttl 43200" "$FAKE/token.log"
check "web install: token on the host, mode 600, same as the laptop's" bash -c "cmp -s '$H/web-etc/token.jwt' '$TMP/state/host-dev-token.jwt' && [ \$(/usr/bin/stat -c %a '$H/web-etc/token.jwt') = 600 ]"
check "web install: the app starts and its address is printed" has "web test app: started, open http://dev-host/" "$TMP/out"
check "web install: the token is in no output or command line" no_token_shown
check "web install: no work directory is left on the host" bash -c "! ls /tmp | grep -q '^catalog-host\\.'"
run install
check "web install again: only already for the app, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'package novarc-catalog-web-test: already installed' '$TMP/out' && grep -qF 'host token: already' '$TMP/out' && grep -qF 'web test app: already running' '$TMP/out' && [ \$(wc -l <'$FAKE/web.log') -eq 1 ]"
check "web install again: no created line from this script" bash -c "! grep 'created' '$TMP/out' | grep -qv 'fake installer'"
touch "$FAKE/token.ended"; run install
check "web install with an ended token: only the token is replaced" bash -c "grep -qF 'host token: created' '$TMP/out' && [ \$(grep -c '(created)' '$TMP/out') -eq 0 ]"
echo changed >"$FAKE_CONTENT/novarc-catalog-server"; run install
check "install: a server package built again with the same version is installed" bash -c "grep -qF 'package novarc-catalog-server: installed 1.0.0-1 (created)' '$TMP/out' && grep -qF 'package novarc-catalog-sync: already installed' '$TMP/out'"
run install
check "install: and the next run says already" has "package novarc-catalog-server: already installed 1.0.0-1" "$TMP/out"

web_host; wipe "$WEBDEBS"; run install
check "web install without the package: exit 1, names it and the build command, no remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'install: no novarc-catalog-web-test package in' '$TMP/out' && grep -qF './cat-ctl.sh build --deb' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
web_host; echo 11 >"$H/installer.rc"; run install
check "web install: an installer failure stops before the app, its code is returned" bash -c "[ \"\$(cat '$TMP/rc')\" = 11 ] && ! grep -q web-test '$FAKE/dpkg.log' && [ ! -e '$FAKE/token.log' ]"
web_host; touch "$FAKE/token.fail"; run install
check "web install: a failed signature exits 1, the app is not started" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'signing on the laptop failed' '$TMP/out' && [ ! -e '$FAKE/web.log' ]"
web_host; touch "$H/web.fail"; run install
check "web install: an app that does not start exits 1 and names the logs" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'did not start; see: catalog-host.sh logs web' '$TMP/out'"
web_host; set_host prod prod-host ssh ec2-user us-west-2; fill_arns prod; run --env prod install
check "prod install: no app, no HTTPS option, no token" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && ! grep -q -- --https-localhost '$FAKE/installer.log' && ! grep -q web-test '$FAKE/dpkg.log' && [ ! -e '$FAKE/token.log' ]"
run --env prod token
ok "prod token: exit 1" 1
run --env prod start web
ok "prod start web: exit 2" 2

web_host; run token
check "token before the install: exit 1, says to install" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'is not installed on dev-host: run install' '$TMP/out'"
run install; run token
check "token again: kept, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'host token: already' '$TMP/out'"
: >"$FAKE/web.log"; run token --new
check "token --new: replaced, the app is not restarted" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'host token: created' '$TMP/out' && cmp -s '$H/web-etc/token.jwt' '$TMP/state/host-dev-token.jwt' && [ ! -s '$FAKE/web.log' ]"
check "token: never in an output or a command line" no_token_shown
run check --new
ok "--new with another command: exit 2" 2

web_host; run check
check "check before the install: names the app, its token, exit 1" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'missing package novarc-catalog-web-test (run install)' '$TMP/out' && grep -qF 'missing host token' '$TMP/out' && grep -q 'catalog-install --check --https-localhost' '$FAKE/installer.log'"
run install; run check
check "check after the install: nothing missing, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && ! grep -q missing '$TMP/out'"

web_ready() { web_host; host_installed; rm -f "$H/pkg"; run install; host_installed; }
web_ready; run status
check "web status: exit 0 and every line of the app" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'ok package novarc-catalog-web-test 1.0.0+aaa equals the local .deb' '$TMP/out' && grep -qF 'ok web test app is running' '$TMP/out' && grep -qF 'ok https://localhost answers on the host with a trusted certificate' '$TMP/out' && grep -qF 'ok http://dev-host/ opens from this laptop' '$TMP/out' && grep -qF 'ok host token valid until 2026-12-29T12:00:00Z' '$TMP/out'"
check "web status: the token is not shown" no_token_shown
echo 000 >"$H/page.code"; run status
check "web status: a closed web port exits 1 and names the AWS firewall" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'allow HTTP port 80 from your address' '$TMP/out'"
rm -f "$H/page.code"; echo 000 >"$H/https.code"; run status
check "web status: HTTPS not answering is a failure" has "fail https://localhost does not answer 401 on the host (got 000)" "$TMP/out"
rm -f "$H/https.code"; touch "$FAKE/token.ended"; run status
check "web status: an ended token names the command" has "fail host token has ended or is not valid: run catalog-host.sh token" "$TMP/out"
rm -f "$FAKE/token.ended"; echo other >"$H/web-etc/token.jwt"; run status
check "web status: another token on the host is a failure" has "fail host token differs from the laptop's" "$TMP/out"
echo changed >"$FAKE_CONTENT/novarc-catalog-sync"; run status
check "status: a package built again with the same version is a failure" has "fail package novarc-catalog-sync 1.0.0 was built again since: run install" "$TMP/out"

web_ready; : >"$FAKE/web.log"; run stop web
check "stop web: only the app" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'web test app: stopped' '$TMP/out' && [ ! -e '$FAKE/ctl.log' ]"
run stop web; check "stop web again: already" has "web test app: already stopped" "$TMP/out"
run start web; check "start web: started" has "web test app: started" "$TMP/out"
run start web; check "start web again: already" has "web test app: already running" "$TMP/out"
run restart web; check "restart web: restarted" has "web test app: restarted" "$TMP/out"
run stop; check "stop: catalog-ctl all and the app" bash -c "grep -qx 'catalog-ctl stop all' '$FAKE/ctl.log' && grep -qF 'web test app: stopped' '$TMP/out'"
run restart https; check "restart https goes to catalog-ctl" bash -c "grep -qx 'catalog-ctl restart https' '$FAKE/ctl.log' && ! grep -q 'web test app' '$TMP/out'"
run logs web --lines 5; check "logs web: the app's journal with the count" has "journal web -u novarc-catalog-web-test.service -n 5" "$TMP/out"
run logs; check "logs: catalog-ctl, then the app" bash -c "grep -qF 'ctl output: logs all' '$TMP/out' && grep -qF 'journal web' '$TMP/out'"

web_ready; mkdir -p "$H/web-notes"; run purge
check "web purge: the app goes first, with its token; the notes stay" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -- --purge '$FAKE/dpkg.log' | head -1 | grep -q web-test && [ ! -e '$H/web-etc' ] && [ -d '$H/web-notes' ]"
run purge
check "web purge again: three times already removed" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && [ \$(grep -c 'already removed' '$TMP/out') -eq 3 ]"
web_ready; mkdir -p "$H/web-notes"; run purge --database
check "web purge --database: the notes go too" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'web test notes: removed' '$TMP/out' && [ ! -e '$H/web-notes' ]"
run purge --database
check "web purge --database again: notes already removed" has "web test notes: already removed" "$TMP/out"

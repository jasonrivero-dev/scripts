#!/usr/bin/env bash
# Tests cat-ctl.sh with fake cargo, sqlx, aws, systemctl, sudo and journalctl on a private PATH. Touches nothing real.
set -uo pipefail
PYTHON="$(command -v python3)"

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; export BIN FAKE HOME="$TMP/home" TMP SRVB="$TMP/opt/novarc/catalog/catalog-server"
R="$TMP/repo"; C="$TMP/crepo"; ETC="$TMP/etc/novarc/catalog"; NH="$TMP/var/opt/novarc"; OWNERCFG="$TMP/owner-aws-config"
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE" "$HOME" "$TMP/mk"
export TMPDIR="$TMP/mk"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/sync-profiles.awk" "$R/catalog-server/"
cp "$SRC/cat-ctl.sh" "$SRC/cat-ctl.conf" "$SRC/database.conf" "$SRC/api.conf" "$SRC/protected-lib.sh" "$R/catalog-server/"
cp -R "$SRC/lib" "$R/catalog-server/"
W="$R/catalog-server/web-test"; WEBDEB="$R/catalog-server/local/deb"
mkdir -p "$W/server/bin" "$W/server/lib" "$W/app/lib" "$W/app/web"; cp -R "$SRC/web-test/package" "$SRC/web-test/web-test.conf" "$W/"
touch "$W/server/bin/server.dart" "$W/app/lib/main.dart"; for d in server app; do touch "$W/$d/pubspec.yaml" "$W/$d/pubspec.lock"; done
printf '#!/bin/bash\necho "web-test.sh $*" >>"$FAKE/calls.log"\n[ -f "$FAKE/fail_page" ] && exit 1\nmkdir -p "$(dirname "$0")/app/build/web"; echo page >"$(dirname "$0")/app/build/web/index.html"\n' >"$W/web-test.sh"; chmod +x "$W/web-test.sh"
sed -i "s|^PROGRESS_POLL_SECONDS=.*|PROGRESS_POLL_SECONDS=0.05|; s|^PROGRESS_HEARTBEAT_SECONDS=.*|PROGRESS_HEARTBEAT_SECONDS=1|" "$R/catalog-server/cat-ctl.conf"
sed -i "s|^API_SECRETS_FILE=.*|API_SECRETS_FILE=$ETC/API-DB.secrets|" "$R/catalog-server/api.conf"
sed -i "s|^CONF_DIR=.*|CONF_DIR=$ETC|; s|^SECRETS_FILE=.*|SECRETS_FILE=$ETC/DB.secrets|; s|^ENV_FILE=.*|ENV_FILE=$ETC/catalog.env|" "$R/catalog-server/database.conf"
for s in install-prerequisites; do
  printf '#!/bin/bash\necho "%s $*" >>"$FAKE/calls.log"\n[ -f "$FAKE/fail_%s" ] && exit 1\nexit 0\n' "$s" "$s" >"$R/catalog-server/$s.sh"; chmod +x "$R/catalog-server/$s.sh"
done
sed -i "s|^RUN_BINARY=.*|RUN_BINARY=$TMP/opt/novarc/catalog/catalog-sync|; s|^RUN_CONFIG=.*|RUN_CONFIG=$ETC/catalog-sync.toml|; s|^RUN_PATH=.*|RUN_PATH=$BIN|; s|^NOVARC_HOME=.*|NOVARC_HOME=$NH|; s|^OWNER_AWS_CONFIG=.*|OWNER_AWS_CONFIG=$OWNERCFG|" "$R/catalog-server/cat-ctl.conf"
sed -i "s|^CATALOG_REPO=.*|CATALOG_REPO=$C|; s|^SYSTEM_LOG_DIR=.*|SYSTEM_LOG_DIR=$TMP/syslog|; s|^DROPIN_DIR=.*|DROPIN_DIR=$TMP/run/timer.d|" "$R/catalog-server/cat-ctl.conf"
sed -i "s|^SERVER_RUN_BINARY=.*|SERVER_RUN_BINARY=$TMP/opt/novarc/catalog/catalog-server|" "$R/catalog-server/cat-ctl.conf"
B="$R/catalog-server/cat-ctl.sh"
for t in bash sh env grep sed awk sort head tail tr cut printf cat dirname readlink mkdir rm rmdir mktemp date touch cp chmod mv stat basename ls tee seq wc sleep test ln sha256sum diff cmp find fold xargs md5sum; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
fake() { cat >"$BIN/$1"; chmod +x "$BIN/$1"; }
fake cargo <<'X'
#!/bin/bash
echo "cargo $* | KEY=${AWS_ACCESS_KEY_ID-unset} SECRET=${AWS_SECRET_ACCESS_KEY-unset} TESTURL=${CATALOG_SYNC_TEST_DATABASE_URL:+set} APIURL=${CATALOG_API_TEST_DATABASE_URL:+set}" >>"$FAKE/calls.log"
[ -n "${CATALOG_API_TEST_DATABASE_URL-}" ] && echo "${CATALOG_API_TEST_DATABASE_URL}" >>"$FAKE/apiurl.seen"
[ -n "${CATALOG_SYNC_TEST_DATABASE_URL-}" ] && echo "${CATALOG_SYNC_TEST_DATABASE_URL}" >>"$FAKE/testurl.seen"
case "$1" in
  build) [ -f "$FAKE/fail_build" ] && exit 101
         [ -f "$FAKE/nobuild" ] || { mkdir -p target/release; echo bin >target/release/catalog-sync; chmod +x target/release/catalog-sync; touch -d "@$(( $(date +%s) + ${RANDOM} ))" target/release/catalog-sync; }
         exit 0 ;;
  fmt) [ -f "$FAKE/fail_fmt" ] && { echo "Diff in src/a.rs"; exit 1; }; [ -f "$FAKE/needs_fmt" ] && [[ "$*" == *--check* ]] && exit 1; exit 0 ;;
  clippy) [ -f "$FAKE/fail_lint" ] && { echo "error: unused variable"; exit 101; }; exit 0 ;;
  test) case "$*" in
          *--lib*) echo "test result: ok. 5 passed; 0 failed; 1 ignored; 0 measured"; echo "test result: ok. 3 passed; 0 failed; 0 ignored; 0 measured" ;;
          *--test*) echo "     Running tests/postgres_api.rs (target/debug/deps/postgres_api-abc)"; [ -f "$FAKE/slow" ] && sleep 3
                    if [ -f "$FAKE/fail_int" ]; then echo "test pg::broken ... FAILED"; printf 'failures:\n\n---- pg::broken stdout ----\nthread panicked: p95 1200 ms\n\nfailures:\n    pg::broken\n\n'; echo "test result: FAILED. 6 passed; 1 failed; 0 ignored"; exit 101; fi
                    echo "test result: ok. 7 passed; 0 failed; 0 ignored" ;;
        esac ;;
  audit) echo "AUDIT_ARGS $*" >>"$FAKE/audit.args"; [ -f "$FAKE/fail_audit" ] && { echo "ID:       RUSTSEC-2099-0001"; echo "Crate:    badcrate"; echo "error: 1 vulnerability found!"; exit 1; }; exit 0 ;;
  deb) mkdir -p target/debian; case "$3" in catalog-server) touch target/debian/novarc-catalog-server_0.1.0_amd64.deb ;; *) touch target/debian/novarc-catalog-sync_0.1.0_amd64.deb ;; esac ;;
esac
exit 0
X
fake sqlx <<'X'
#!/bin/bash
echo "sqlx $* | DBURL=${DATABASE_URL:+set} KEY=${AWS_ACCESS_KEY_ID-unset}" >>"$FAKE/calls.log"
[ -n "${DATABASE_URL-}" ] || exit 1
[ -f "$FAKE/sqlx_fail" ] && exit 1
case "$2" in
  info) n="$(cat "$FAKE/pending" 2>/dev/null || echo 0)"; echo "1/installed init"; for i in $(seq 1 "$n"); do echo "$((i+1))/pending next"; done ;;
  run) echo 0 >"$FAKE/pending" ;;
esac
exit 0
X
fake aws <<'X'
#!/bin/bash
echo "aws $* | KEY=${AWS_ACCESS_KEY_ID-unset} PROFILE=${AWS_PROFILE-unset} HOME=$HOME" >>"$FAKE/calls.log"
p=""; for ((i=1;i<=$#;i++)); do [ "${!i}" = --profile ] && { j=$((i+1)); p="${!j}"; }; done
case "$1 $2" in
  "sts get-caller-identity") [ -f "$FAKE/login_$p" ] && echo 123456789012 ;;
  "sso login") [ -f "$FAKE/login_fails" ] || touch "$FAKE/login_$p" ;;
  "sso logout") rm -f "$FAKE"/login_ota3-* ;;
esac
X
fake id <<'X'
#!/bin/bash
case "$1" in -u) echo 1000 ;; -un) echo owner ;; -nG) cat "$FAKE/idg" 2>/dev/null || echo "owner novarc" ;; esac
X
fake getent <<'X'
#!/bin/bash
case "$1 $2" in
  "group novarc") [ -f "$FAKE/group" ] && echo "novarc:x:990:$(cat "$FAKE/members" 2>/dev/null)" ;;
  "passwd novarc") [ -f "$FAKE/user" ] && echo "novarc:x:990:990::/nonexistent:/usr/sbin/nologin" ;;
  *) exit 2 ;;
esac
X
fake getfacl <<'X'
#!/bin/bash
[ -f "$FAKE/noacl_tool" ] && exit 127
f="${@: -1}"; k="$FAKE/facl/$(printf '%s' "$f" | tr / _)"
if [ -f "$k" ]; then cat "$k"; else printf 'user::rw-\ngroup::r--\nother::---\n'; fi
X
fake sudo <<'X'
#!/bin/bash
echo "sudo $*" >>"$FAKE/calls.log"
if [ "$1" = -u ]; then shift 2; fi
cmd="$1"; shift
meta() { printf '%s' "$FAKE/meta/$(printf '%s' "$1" | tr / _)"; }
case "$cmd" in
  stat) f="${@: -1}"; if [ -f "$(meta "$f")" ]; then cat "$(meta "$f")"; else exit 1; fi ;;
  usermod) echo "$2 $3" >>"$FAKE/usermod.log"; echo "owner" >"$FAKE/members" ;;
  install)
    dir=0; o=root; g=root; m=755; args=()
    while [ "$#" -gt 0 ]; do case "$1" in -d) dir=1; shift ;; -o) o="$2"; shift 2 ;; -g) g="$2"; shift 2 ;; -m) m="$2"; shift 2 ;; *) args+=("$1"); shift ;; esac; done
    d="${args[${#args[@]}-1]}"
    if [ "$dir" -eq 1 ]; then mkdir -p "$d"; else cp "${args[0]}" "$d"; fi
    printf '%s %s:%s\n' "$m" "$o" "$g" >"$(meta "$d")" ;;
  getfacl) exec getfacl "$@" ;;
  *) exec "$cmd" "$@" ;;
esac
X
fake dpkg <<'X'
#!/bin/bash
[ "$1" = --print-architecture ] && echo amd64
X
fake dart <<'X'
#!/bin/bash
echo "dart $*" >>"$FAKE/calls.log"; [ -f "$FAKE/fail_dart" ] && exit 1
[ "$1 $2" = "compile exe" ] && echo ELF >"$5"
X
fake dpkg-deb <<'X'
#!/bin/bash
mk_x() { mkdir -p "$1/opt/novarc/catalog" "$1/usr/lib/systemd/system"; echo "ELF password" >"$1/opt/novarc/catalog/catalog-server"
  echo "bind = 127.0.0.1" >"$1/opt/novarc/catalog/catalog-server.toml"; echo "[Service]" >"$1/usr/lib/systemd/system/novarc-catalog-server.service"; }
mk_c() { printf '#!/bin/sh\necho "created: x"\n' >"$1/postinst"; printf '#!/bin/sh\necho "already: x"\n' >"$1/postrm"; cp "$1/postrm" "$1/prerm"; echo "Package: x" >"$1/control"; }
case "$1" in
  -f) cat "$FAKE/debver" 2>/dev/null || echo 0.1.0 ;;
  -c) if [ -f "$FAKE/deb.list" ]; then cat "$FAKE/deb.list"; else
        echo "drwxr-xr-x root/root 0 2026-12-17 10:00 ./"
        echo "-rwxr-xr-x root/root 1234 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server"
        echo "-rw-r--r-- root/root 100 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server.toml"
        echo "-rw-r--r-- root/root 100 2026-12-17 10:00 ./usr/lib/systemd/system/novarc-catalog-server.service"
        echo "-rw-r--r-- root/root 100 2026-12-17 10:00 ./usr/lib/systemd/system/novarc-catalog-https.service"
        echo "-rw-r--r-- root/root 100 2026-12-17 10:00 ./opt/novarc/catalog/https/Caddyfile"
        echo "-rw-r--r-- root/root 100 2026-12-17 10:00 ./usr/share/doc/novarc-catalog-server/copyright"
        for n in catalog-install catalog-ctl; do echo "-rwxr-xr-x root/root 100 2026-12-17 10:00 ./opt/novarc/catalog/$n"; done
        echo "-rw-r--r-- root/root 100 2026-12-17 10:00 ./opt/novarc/catalog/scram-verifier.py"
        for n in constants common preconditions dependencies aws database api_role files services https drop_data; do echo "-rw-r--r-- root/root 100 2026-12-17 10:00 ./opt/novarc/catalog/catalog-install.d/$n.sh"; done; fi ;;
  -x) if [ -d "$FAKE/xtree" ]; then cp -r "$FAKE/xtree/." "$3"; else mk_x "$3"; fi ;;
  -e) if [ -d "$FAKE/ctl" ]; then cp -r "$FAKE/ctl/." "$3"; else mk_c "$3"; fi ;;
  --root-owner-group) [ -f "$FAKE/fail_webdeb" ] && exit 1; rm -rf "$TMP/webroot"; cp -r "$3" "$TMP/webroot"; echo deb >"$4" ;;
  *) exit 1 ;;
esac
X
fake dpkg-query <<'X'
#!/bin/bash
if [ "$1" = --control-show ]; then
  [ "$3" = md5sums ] && [ ! -f "$FAKE/other_files" ] || exit 0
  d="$(mktemp -d)"; dpkg-deb -x x "$d"; (cd "$d" && find . -type f -printf '%P\0' | xargs -0 md5sum); rm -rf "$d"; exit 0
fi
case "${@: -1}" in novarc-catalog-server) f="$FAKE/pkgver.server" ;; *) f="$FAKE/pkgver" ;; esac
[ -f "$f" ] && printf '%s' "$(cat "$f")"
exit 0
X
fake apt-get <<'X'
#!/bin/bash
echo "apt-get $*" >>"$FAKE/calls.log"
case "$(basename "${@: -1}")" in
  novarc-catalog-server_*) cp "$FAKE/debver" "$FAKE/pkgver.server" 2>/dev/null || echo 0.1.0 >"$FAKE/pkgver.server"
    mkdir -p "$(dirname "$SRVB")"; [ -f "$FAKE/installed_srv" ] && cp "$FAKE/installed_srv" "$SRVB" ;;
  *) cp "$FAKE/debver" "$FAKE/pkgver" 2>/dev/null || echo 0.1.0 >"$FAKE/pkgver"
    mkdir -p "$(dirname "$RB")"; [ -f "$FAKE/installed_bin" ] && cp "$FAKE/installed_bin" "$RB" ;;
esac
X
fake journalctl <<'X'
#!/bin/bash
echo "journalctl $*" >>"$FAKE/calls.log"; echo "journal line"
X
fake systemctl <<'X'
#!/bin/bash
echo "systemctl $*" >>"$FAKE/calls.log"
case "$1" in
  list-unit-files) [ -f "$FAKE/installed" ] && echo "$2 enabled" ;;
  show) case "$*" in
          *InvocationID*) echo "InvocationID=$(cat "$FAKE/invocation" 2>/dev/null || echo abc123)"; echo "Result=$(cat "$FAKE/result" 2>/dev/null || echo success)"; echo "ExecMainStatus=$(cat "$FAKE/exitcode" 2>/dev/null || echo 0)" ;;
          *) case "$4" in
               ActiveState) cat "$FAKE/state" 2>/dev/null || echo inactive ;;
               Result) cat "$FAKE/result" 2>/dev/null || echo success ;;
               NeedDaemonReload) [ -f "$FAKE/needreload" ] && echo yes || echo no ;;
               LastTriggerUSec) cat "$FAKE/lasttrigger" 2>/dev/null ;;
               TimersMonotonic) echo "{ OnBootUSec=2min ; next_elapse=1min }{ OnUnitActiveUSec=$(cat "$FAKE/interval" 2>/dev/null || echo 1h) ; next_elapse=1h }" ;;
             esac ;;
        esac ;;
  is-active) case "$*" in *.service*) [ -f "$FAKE/svc_activating" ] && { echo activating; exit 3; }; [ -f "$FAKE/svc_active" ] && { echo active; exit 0; } ;; *) [ -f "$FAKE/active" ] && { echo active; exit 0; } ;; esac; echo inactive; exit 3 ;;
  is-enabled) [ -f "$FAKE/disabled" ] && { echo disabled; exit 1; }; echo enabled; exit 0 ;;
  list-timers) echo "Mon 2026-12-07 23:00:00 UTC 5min left" ;;
  daemon-reload) rm -f "$FAKE/needreload"; [ -f "$FAKE/fail_reload" ] && exit 1 ;;
  reset-failed) rm -f "$FAKE/state" ;;
  start) case "$2" in
           *.timer) touch "$FAKE/active" ;;
           *.service) [ -f "$FAKE/limit_hit" ] && [ "$(cat "$FAKE/state" 2>/dev/null)" = failed ] && exit 1; echo run >>"$FAKE/service.runs"; [ -f "$FAKE/fail_unit" ] && { echo failed >"$FAKE/state"; echo exit-code >"$FAKE/result"; echo 3 >"$FAKE/exitcode"; exit 1; } ;;
         esac ;;
  restart) echo "restart $2" >>"$FAKE/order.log"; echo run >>"$FAKE/service.runs"; [ -f "$FAKE/fail_unit" ] && { echo failed >"$FAKE/state"; exit 1; } ;;
  stop) case "$2" in *.timer) echo "stop timer" >>"$FAKE/order.log"; rm -f "$FAKE/active" ;; *.service) echo "stop service" >>"$FAKE/order.log"; [ -f "$FAKE/fail_stop_service" ] && exit 1; rm -f "$FAKE/svc_active" "$FAKE/svc_activating" ;; esac ;;
esac
exit 0
X
export PATH="$BIN"
CALLS="$FAKE/calls.log"
run() { bash "$B" "$@" >"$TMP/out" 2>&1; RC=$?; }
repo_config() { cat <<'T'
# repo config
[logging]
directory = "./logs"

[[sources]]
key = "unstable-packages"
kind = "apt_packages"
bucket = "novarc-repo-unstable-dev"
aws_profile = "ota3-dev"
stage = "unstable"

[[sources]]
key = "staging-packages"
bucket = "novarc-repo-stable-prod"
aws_profile = "ota3-prod"
stage = "staging"

[[sources]]
key = "prod-packages"
bucket = "novarc-repo-stable-prod"
aws_profile = "ota3-prod"
stage = "prod"

[artifacts.dev]
bucket = "novarc-artifacts-ota3-dev"
aws_profile = "ota3-dev"
sbom_template = "x"

[artifacts.prod]
bucket = "novarc-artifacts-ota3-prod"
aws_profile = "ota3-prod"
sbom_template = "y"
T
}
installed_config() { repo_config | grep -v '^aws_profile' | sed 's|^directory = .*|directory = "/var/log/novarc/catalog"|'; }
mkinstalled() { installed_config >"$ETC/catalog-sync.toml"; printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC/catalog-sync.toml" | tr / _)"; }
world() {
  rm -rf "${FAKE:?}"/* "${C:?}" "${TMP:?}/syslog" "${TMP:?}/run" "${TMP:?}/etc" "${TMP:?}/var"
  mkdir -p "$NH"; echo "robot-id-and-secret" >"$NH/configure"; mkdir -p "$FAKE/meta"; printf '755 owner:owner\n' >"$FAKE/meta/$(printf '%s' "$NH" | tr / _)"
  printf '[profile other]\nregion = us-east-1\n\n[sso-session novarc]\nsso_start_url = https://x.example/start\nsso_region = us-west-2\n\n[profile ota3-dev]\n# managed by aws-profiles-setup\nsso_session = novarc\nsso_account_id = 778068857739\nsso_role_name = AdministratorAccess\n\n[profile ota3-prod]\nsso_session = novarc\nsso_account_id = 130361465534\nsso_role_name = ReadOnlyAccess\n' >"$OWNERCFG"
  mkdir -p "$C/.git" "$C/migrations" "$C/config" "$C/logs" "$ETC" "$FAKE/meta" "$FAKE/facl"
  printf '# c\nCATALOG_SYNC_DATABASE__URL=postgres://catalog:Pw-Secret_9@127.0.0.1:5432/catalog\n' >"$ETC/catalog.env"
  echo x >"$ETC/DB.secrets"
  printf '751 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC" | tr / _)"
  printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC/catalog.env" | tr / _)"
  printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC/DB.secrets" | tr / _)"
  touch "$FAKE/group" "$FAKE/user"; echo owner >"$FAKE/members"
  repo_config >"$C/config/catalog-sync.toml"
  : >"$CALLS"
}
PWS="Pw-Secret_9"
export AWS_ACCESS_KEY_ID=AMBIENTKEY AWS_SECRET_ACCESS_KEY=AMBIENTSECRET AWS_PROFILE=ambient

check "help exits 0" bash -c "bash '$B' --help | grep -q 'init' && bash '$B' -h >/dev/null"
run; check "no command: exit 2" test "$RC" -eq 2
run bogus; check "unknown command: exit 2" test "$RC" -eq 2
printf '#!/bin/bash\necho "catalog-host.sh $*" >>"$FAKE/calls.log"\nexit "$(cat "$FAKE/host.rc" 2>/dev/null || echo 0)"\n' >"$R/catalog-server/catalog-host.sh"; chmod +x "$R/catalog-server/catalog-host.sh"
world; run deploy
check "deploy: builds both packages, then runs the host script install" bash -c "[ '$RC' -eq 0 ] && grep -q 'cargo deb -p catalog-sync' '$CALLS' && grep -q 'cargo deb -p catalog-server' '$CALLS' && [ \$(grep -n 'cargo deb -p catalog-server' '$CALLS' | cut -d: -f1) -lt \$(grep -n '^catalog-host.sh install' '$CALLS' | cut -d: -f1) ]"
world; run deploy --env prod
check "deploy --env prod passes the env to the host script" bash -c "grep -qx 'catalog-host.sh --env prod install' '$CALLS'"
world; echo 11 >"$FAKE/host.rc"; run deploy
check "deploy: the exit code of the install is returned" test "$RC" -eq 11
rm -f "$FAKE/host.rc"
world; printf '%s\n' "-rwxr-xr-x root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server" >"$FAKE/deb.list"; run deploy
check "deploy: a failed content check stops before the host script" bash -c "[ '$RC' -eq 1 ] && ! grep -q '^catalog-host.sh' '$CALLS' && grep -q 'nothing was installed on the host' '$TMP/out'"
world; run deploy --frobnicate
check "deploy: an unknown option exits 2, nothing runs" bash -c "[ '$RC' -eq 2 ] && ! grep -q 'cargo' '$CALLS'"
world; run deploy --env
check "deploy --env without a name exits 2" test "$RC" -eq 2

world; run init
check "init: exit 0" test "$RC" -eq 0
check "init: order is installer, migrations, aws" bash -c "grep -E '^(install-prerequisites|sqlx migrate info|aws sts)' '$CALLS' | head -3 | awk '{print \$1}' | tr '\n' '|' | grep -qx 'install-prerequisites|sqlx|aws|'"
check "init: no pending: says already applied" has "migrations: already applied" "$TMP/out"
check "init: logs in each profile once (duplicate in toml ignored)" bash -c "[ \$(grep -c '^aws sso login --use-device-code --no-browser --profile ota3-dev' '$CALLS') -eq 1 ] && [ \$(grep -c '^aws sso login --use-device-code --no-browser --profile ota3-prod' '$CALLS') -eq 1 ]"
: >"$CALLS"; run init
check "init again: already logged in, no new login" bash -c "[ '$RC' -eq 0 ] && grep -q 'ota3-dev: already logged in as novarc' '$TMP/out' && ! grep -q 'sso login' '$CALLS'"
world; echo 2 >"$FAKE/pending"; run init
check "pending migrations: run, then verified" bash -c "grep -q 'sqlx migrate run' '$CALLS' && grep -q 'migrations: applied' '$TMP/out'"
check "migrations: URL given by environment, not argument" bash -c "grep -q 'DBURL=set' '$CALLS' && ! grep -q '$PWS' '$CALLS'"
check "init: password never printed" hasnt "$PWS" "$TMP/out"
check "init: ambient AWS keys unset for aws and sqlx" bash -c "! grep -q 'AMBIENT' '$CALLS' && grep '^aws sts' '$CALLS' | head -1 | grep -q 'KEY=unset PROFILE=unset'"
world; touch "$FAKE/fail_install-prerequisites"; run init
check "install-prerequisites failure stops init, exit 1" bash -c "[ '$RC' -eq 1 ] && ! grep -q sqlx '$CALLS'"
world; touch "$FAKE/sqlx_fail"; run init
check "migration failure: exit 1, no aws login attempted" bash -c "[ '$RC' -eq 1 ] && ! grep -q 'sso login' '$CALLS'"
world; touch "$FAKE/login_fails"; run init
check "aws login failure: exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'login failed' '$TMP/out'"
world; rm -rf "${C:?}/.git"; run init
check "missing repository: exit 1" test "$RC" -eq 1
world; : >"$ETC/catalog.env"; run init
check "no URL in the env file: exit 1 with hint" bash -c "[ '$RC' -eq 1 ] && grep -q 'run ./local-install.sh' '$TMP/out'"

world; run build
check "build: builds, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'binary: built' '$TMP/out'"
touch "$FAKE/nobuild"; run build
check "build again: already up to date" has "already up to date" "$TMP/out"
check "build: ambient keys unset" bash -c "! grep -q AMBIENT '$CALLS'"
rm -f "$FAKE/nobuild"; run build --deb
check "build --deb: runs cargo deb for the package" bash -c "grep -q 'cargo deb -p catalog-sync' '$CALLS' && grep -q '.deb' '$TMP/out'"
world; touch "$FAKE/fail_build"; run build
check "build failure: exit 1" test "$RC" -eq 1
run build --bogus; check "build bad option: exit 2" test "$RC" -eq 2

# the web test app's package
webdeb() { find "$WEBDEB" -name 'novarc-catalog-web-test_*.deb' 2>/dev/null; }
sed -i "s/^WEB_BASE_VERSION=.*/WEB_BASE_VERSION=2.3.4-rc5/" "$W/package/package.conf"
rm -rf "$WEBDEB"; world; run build --deb
check "web package: built, path printed, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -qE 'package: .*novarc-catalog-web-test_2.3.4~rc5\+[0-9a-f]{12}_amd64.deb \(created\)' '$TMP/out'"
UNITF="$TMP/webroot/usr/lib/systemd/system/novarc-catalog-web-test.service"
check "web package: program, page and scripts are in it" bash -c "[ -x '$TMP/webroot/opt/novarc/catalog-web-test/server' ] && [ -f '$TMP/webroot/opt/novarc/catalog-web-test/web/index.html' ] && [ -x '$TMP/webroot/DEBIAN/postinst' ] && [ -x '$TMP/webroot/DEBIAN/prerm' ] && [ -x '$TMP/webroot/DEBIAN/postrm' ]"
check "web package: the service runs as its own account on port 80 with the page name and the limits" bash -c "grep -qx 'User=novarc-web-test' '$UNITF' && grep -q -- '--bind 0.0.0.0:80 --page-hosts catalog-dev' '$UNITF' && grep -q -- '--app-version 2.3.4-rc5 ' '$UNITF' && grep -q -- '--api-url https://localhost' '$UNITF' && grep -q -- '--proxy-body-max-bytes 65536 ' '$UNITF' && ! grep -qi 'note\|StateDirectory' '$UNITF'"
check "web package: no setting name is left in a file" bash -c "! grep -rqE '@[A-Z_]+@' '$TMP/webroot'"
FIRST="$(webdeb)"; : >"$CALLS"; run build --deb
check "web package again: already built, nothing compiled" bash -c "[ '$RC' -eq 0 ] && grep -q 'package: already built' '$TMP/out' && ! grep -q '^dart' '$CALLS'"
echo "// changed" >>"$W/server/bin/server.dart"; run build --deb
check "web package: a changed source gives a new version and replaces the old file" bash -c "[ '$RC' -eq 0 ] && [ '$(webdeb)' != '$FIRST' ] && [ $(webdeb | wc -l) -eq 1 ]"
for f in fail_page fail_dart fail_webdeb; do
  rm -rf "$WEBDEB"; world; touch "$FAKE/$f"; run build --deb
  check "web package: $f: exit 1, no package left" bash -c "[ '$RC' -eq 1 ] && [ -z '$(webdeb)' ]"
done
world; mkdir -p "$W/app/build/web"; touch "$W/app/build/web/my-token.txt"; run build --deb
check "web package: a file named like a token is refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'my-token.txt matches the denied pattern' '$TMP/out'"
rm -f "$W/app/build/web/my-token.txt"; echo "WEB_BOGUS=1" >>"$W/package/package.conf"; run build --deb
check "web package: an unknown setting is refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'unknown key' '$TMP/out'"
cp "$SRC/web-test/package/package.conf" "$W/package/"
for v in 1.1 1.1.0-rc 1.1.0-beta1 1.1.0~rc1; do
  sed -i "s/^WEB_BASE_VERSION=.*/WEB_BASE_VERSION=$v/" "$W/package/package.conf"; rm -rf "$WEBDEB"; run build --deb
  check "web package: the version $v is refused" bash -c "[ '$RC' -eq 1 ] && [ -z '$(webdeb)' ] && grep -q 'WEB_BASE_VERSION' '$TMP/out'"
done
cp "$SRC/web-test/package/package.conf" "$W/package/"

world; run test
check "test: all pass, exit 0" test "$RC" -eq 0
check "test: table header" has "RESULT   STAGE" "$TMP/out"
check "test: unit row sums its result lines (8 passed, 1 ignored)" bash -c "grep -E '^PASS +unit +8 +0 +1' '$TMP/out'"
check "test: integration row" bash -c "grep -E '^PASS +integration +7 +0 +0' '$TMP/out'"
check "test: lint row" bash -c "grep -E '^PASS +lint' '$TMP/out'"
check "test: URL reaches cargo through the environment only" bash -c "grep -q 'TESTURL=set' '$CALLS' && ! grep -q '$PWS' '$CALLS' && ! grep -q '$PWS' '$TMP/out'"
check "test: URL is the env file one with the test database" has "postgres://catalog:$PWS@127.0.0.1:5432/catalog_test" "$FAKE/testurl.seen"
check "test: the note names the test database" has "postgres tests on (database catalog_test)" "$TMP/out"
check "test: only the integration stage gets the URL" bash -c "grep 'test --workspace --lib' '$CALLS' | grep -vq 'TESTURL=set'"
check "test: no API role secrets: the role test is skipped, noted" bash -c "! grep -q 'APIURL=set' '$CALLS' && grep -q 'read-only role test skipped' '$TMP/out'"
world; APW=apisecretpw99; printf 'CATALOG_API_ROLE=catalog_api\nCATALOG_API_PASSWORD=%s\n' "$APW" >"$ETC/API-DB.secrets"; run test
check "test: API role URL is the test database with the role login" has "postgres://catalog_api:$APW@127.0.0.1:5432/catalog_test" "$FAKE/apiurl.seen"
check "test: API role URL reaches only the integration stage" bash -c "grep -c 'APIURL=set' '$CALLS' | grep -qx 1 && grep 'test --workspace --test' '$CALLS' | grep -q 'APIURL=set'"
check "test: API role password is never printed or logged" bash -c "! grep -q '$APW' '$CALLS' && ! grep -q '$APW' '$TMP/out'"
check "test: the note names the read-only role" has "read-only role catalog_api on" "$TMP/out"
world; touch "$FAKE/fail_int"; run test
check "test: a failed stage prints the failures block with the panic message" bash -c "grep -q 'thread panicked: p95 1200 ms' '$TMP/out' && grep -q '^failures:' '$TMP/out'"
check "test: failing stage: exit 1" test "$RC" -eq 1
check "test: failing stage shown FAIL with counts" bash -c "grep -E '^FAIL +integration +6 +1' '$TMP/out'"
check "test: failing test name shown" has "test pg::broken ... FAILED" "$TMP/out"
check "test: other stages still reported" bash -c "grep -qE '^PASS +unit' '$TMP/out'"
world; run test --stage integration
check "test: progress lines for the target start and end, with seconds" bash -c "grep -q 'integration: postgres_api ... started' '$TMP/out' && grep -qE 'integration: postgres_api \.\.\. ok \([0-9]+ s\)' '$TMP/out'"
check "test: progress lines come before the table" bash -c "[ \$(grep -n 'postgres_api ... started' '$TMP/out' | cut -d: -f1) -lt \$(grep -n '^RESULT' '$TMP/out' | cut -d: -f1) ]"
check "test: the sudo read is announced before the stages" bash -c "grep -q 'reading the database passwords from $ETC for the integration stage (sudo may ask' '$TMP/out'"
check "test: progress lines hold no URL or password" bash -c "! grep -q '$PWS' '$TMP/out'"
touch "$FAKE/slow"; run test --stage integration
check "test: a slow target gets a heartbeat line" bash -c "grep -q 'integration: postgres_api ... still running' '$TMP/out'"
rm -f "$FAKE/slow"; touch "$FAKE/fail_int"; run test --stage integration
check "test: a failed target is reported FAILED in the progress line" bash -c "grep -qE 'integration: postgres_api \.\.\. FAILED' '$TMP/out'"
rm -f "$FAKE/fail_int"
run test --stage fmt
check "test: the sudo announcement only for the integration stage" bash -c "! grep -q 'reading the database passwords' '$TMP/out'"
world; printf 'CATALOG_API_ROLE=catalog_api\nCATALOG_API_PASSWORD=apionlypw\n' >"$ETC/API-DB.secrets"; run test --stage integration --only postgres_api_perf --nocapture
check "test --only: one target of the configured crate, with --nocapture" bash -c "[ '$RC' -eq 0 ] && grep -q 'cargo test -p catalog-server --test postgres_api_perf -- --nocapture |' '$CALLS' && ! grep -q 'test --workspace --test' '$CALLS'"
check "test --only: same URLs as the integration stage, never printed" bash -c "grep -q 'TESTURL=set APIURL=set' '$CALLS' && ! grep -q '$PWS' '$TMP/out' && ! grep -q apionlypw '$TMP/out' && ! grep -q apionlypw '$CALLS'"
check "test --only: cargo output is shown and the table names the target" bash -c "grep -q 'test result: ok. 7 passed' '$TMP/out' && grep -qE '^PASS +integration .*only postgres_api_perf' '$TMP/out'"
run test --stage integration --only postgres_api_perf
check "test --only without --nocapture: no -- --nocapture" bash -c "[ '$RC' -eq 0 ] && grep -c -- '--nocapture' '$CALLS' | grep -qx 1 && grep -q 'cargo test -p catalog-server --test postgres_api_perf |' '$CALLS'"
touch "$FAKE/fail_int"; run test --stage integration --only postgres_api_perf --nocapture
check "test --only failing: exit 1 and the full output shown" bash -c "[ '$RC' -eq 1 ] && grep -q 'thread panicked: p95 1200 ms' '$TMP/out' && grep -qE '^FAIL +integration' '$TMP/out'"
run test --only postgres_api_perf; check "test --only needs --stage integration, exit 2" test "$RC" -eq 2
run test --stage unit --only x; check "test --only with another stage, exit 2" test "$RC" -eq 2
run test --nocapture; check "test --nocapture without --only, exit 2" test "$RC" -eq 2
run test --stage integration --only 'a b'; check "test --only with a bad name, exit 2" test "$RC" -eq 2
world; touch "$FAKE/fail_fmt"; run test
check "test: format failure: exit 1, other stages still ran" bash -c "[ '$RC' -eq 1 ] && grep -qE '^FAIL +fmt' '$TMP/out' && grep -qE '^PASS +lint' '$TMP/out'"
world; run test --stage fmt
check "test --stage fmt: only the fmt row" bash -c "[ '$RC' -eq 0 ] && grep -qE '^PASS +fmt' '$TMP/out' && ! grep -qE '^(PASS|FAIL) +(lint|unit|integration)' '$TMP/out'"
world; run format
check "format: already formatted when the check passes" bash -c "[ '$RC' -eq 0 ] && grep -q 'already formatted' '$TMP/out' && ! grep -q 'cargo fmt --all |' '$CALLS'"
world; touch "$FAKE/needs_fmt"; run format
check "format: rewrites when the check fails" bash -c "[ '$RC' -eq 0 ] && grep -q 'formatted' '$TMP/out' && grep -q 'cargo fmt --all |' '$CALLS'"
world; touch "$FAKE/fail_lint"; run test
check "test: lint failure: exit 1, tests still ran" bash -c "[ '$RC' -eq 1 ] && grep -qE '^FAIL +lint' '$TMP/out' && grep -qE '^PASS +unit' '$TMP/out'"
world; : >"$ETC/catalog.env"; run test
check "test without a URL: runs without it, noted" bash -c "grep -q 'postgres tests skipped' '$TMP/out' && ! grep -q 'TESTURL=set' '$CALLS'"
world; sed -i 's/^DB_TEST_NAME=.*/DB_TEST_NAME=/' "$R/catalog-server/database.conf"; run test
check "no DB_TEST_NAME: PostgreSQL tests skipped, never the real database" bash -c "grep -q 'postgres tests skipped' '$TMP/out' && ! grep -q 'TESTURL=set' '$CALLS'"
sed -i 's/^DB_TEST_NAME=.*/DB_TEST_NAME=catalog_test/' "$R/catalog-server/database.conf"
world; echo "postgres://catalog:$PWS@127.0.0.1:5432/catalog?sslmode=disable" | sed 's/^/CATALOG_SYNC_DATABASE__URL=/' >"$ETC/catalog.env"; run test
check "test URL keeps the query string" has "5432/catalog_test?sslmode=disable" "$FAKE/testurl.seen"

# ingest as the service user
RB="$TMP/opt/novarc/catalog/catalog-sync"; export RB
mkrun() { mkdir -p "$(dirname "$RB")"; cat >"$RB" <<Y
#!/bin/bash
echo "catalog-sync \$* | KEY=\${AWS_ACCESS_KEY_ID-unset} HOME=\$HOME URL=\${CATALOG_SYNC_DATABASE__URL:+set} EXTRA=\${EXTRA_SETTING-unset} AMB=\${AMBIENT_VAR-unset} PATH=\$PATH" >>"$FAKE/calls.log"
printf '%s' "\${CATALOG_SYNC_DATABASE__URL-}" >"$FAKE/url.seen"
[ -f "$FAKE/fail_run" ] && exit 3
exit 0
Y
chmod +x "$RB"; mkinstalled; }
world; mkrun; touch "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; run ingest
check "ingest: exit 0 and runs the binary as novarc with the config" bash -c "[ '$RC' -eq 0 ] && grep -q 'sudo -u novarc env' '$CALLS' && grep -q 'catalog-sync --config $ETC/catalog-sync.toml' '$CALLS'"
export AMBIENT_VAR=leak
check "ingest: the binary gets the URL from the env file, through the environment only" bash -c "[ \"\$(cat '$FAKE/url.seen')\" = 'postgres://catalog:$PWS@127.0.0.1:5432/catalog' ] && grep '^catalog-sync' '$CALLS' | grep -q 'URL=set'"
check "ingest: the URL value is in no command line, log or output" bash -c "! grep -q '$PWS' '$CALLS' '$TMP/out'"
check "ingest: nothing ambient reaches the binary (empty environment plus HOME, PATH and the file's variables)" bash -c "grep '^catalog-sync' '$CALLS' | grep -q 'AMB=unset' && grep '^catalog-sync' '$CALLS' | grep -q 'KEY=unset'"
check "ingest: HOME is the novarc home and PATH is RUN_PATH" bash -c "grep '^catalog-sync' '$CALLS' | grep -q 'HOME=$NH' && grep '^catalog-sync' '$CALLS' | grep -q 'PATH=$BIN'"
check "ingest: the sync runs with the novarc HOME" bash -c "grep '^catalog-sync' '$CALLS' | grep -q 'HOME=$NH'"
check "ingest: ambient AWS keys unset inside the service user's call" bash -c "grep 'catalog-sync --config' '$CALLS' | grep -q 'KEY=unset' && ! grep -q AMBIENT '$CALLS'"
check "ingest: AWS login is checked before it runs the sync" bash -c "grep -n 'sts get-caller-identity\|^catalog-sync' '$CALLS' | head -1 | grep -q 'sts'"
world; mkrun; printf '# comment\nEXTRA_SETTING=1\n\nCATALOG_SYNC_DATABASE__URL=postgres://catalog:%s@127.0.0.1:5432/catalog\n' "$PWS" >"$ETC/catalog.env"; run ingest
check "ingest: every NAME=value line of the env file is loaded like systemd does, comments ignored" bash -c "[ '$RC' -eq 0 ] && grep '^catalog-sync' '$CALLS' | grep -q 'EXTRA=1' && grep '^catalog-sync' '$CALLS' | grep -q 'URL=set'"
world; mkrun; printf 'OTHER=1\n' >"$ETC/catalog.env"; run ingest
check "ingest: env file without the URL key: exit 1, binary never called, no value printed" bash -c "[ '$RC' -eq 1 ] && grep -q 'CATALOG_SYNC_DATABASE__URL is not set' '$TMP/out' && ! grep -q '^catalog-sync' '$CALLS'"
world; mkrun; rm -f "$ETC/catalog.env"; run ingest
check "ingest: no env file: exit 1, binary never called" bash -c "[ '$RC' -eq 1 ] && ! grep -q '^catalog-sync' '$CALLS'"
world; mkrun; run ingest --force --source unstable-packages
check "ingest: --force and --source passed through" has "catalog-sync --config $ETC/catalog-sync.toml --force --source unstable-packages" "$CALLS"
world; mkrun; touch "$FAKE/fail_run"; run ingest
check "ingest: a failing sync gives its exit code" bash -c "[ '$RC' -eq 3 ] && grep -q 'ingest: failed (exit 3)' '$TMP/out'"
for bad in "--bogus" "--source" "--source a;b" "--config x" "--source ../x"; do world; mkrun; run ingest $bad; check "ingest '$bad' refused: exit 2, binary never called" bash -c "[ '$RC' -eq 2 ] && ! grep -q '^catalog-sync' '$CALLS'"; done
world; rm -f "$RB"; run ingest
check "ingest without the package: not installed, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'not installed' '$TMP/out' && ! grep -q 'sso login' '$CALLS'"
world; mkrun; rm -f "$FAKE/user"; run ingest
check "ingest without the user novarc: not installed, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'user novarc' '$TMP/out'"
world; mkrun; rm -f "$ETC/catalog-sync.toml"; run ingest
check "ingest without the config: not installed, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'catalog-sync.toml' '$TMP/out'"
world; mkrun; touch "$FAKE/login_fails"; run ingest
check "ingest with AWS login failing: exit 1, binary never called" bash -c "[ '$RC' -eq 1 ] && ! grep -q '^catalog-sync' '$CALLS'"

# stages, migrate, access, aws, install as separate commands
world; run test --stage unit
check "test --stage unit: only the unit row" bash -c "[ '$RC' -eq 0 ] && grep -qE '^PASS +unit' '$TMP/out' && ! grep -qE '^(PASS|FAIL) +(lint|integration)' '$TMP/out' && ! grep -q 'clippy' '$CALLS'"
world; run test --stage integration --stage lint
check "test --stage integration --stage lint: those two rows" bash -c "grep -qE '^PASS +integration' '$TMP/out' && grep -qE '^PASS +lint' '$TMP/out' && ! grep -qE '^PASS +unit' '$TMP/out'"
run test --stage bogus; check "test bad stage: exit 2" test "$RC" -eq 2
run test --bogus; check "test bad option: exit 2" test "$RC" -eq 2
world; echo 1 >"$FAKE/pending"; run migrate
check "migrate alone: applies the pending migration" bash -c "[ '$RC' -eq 0 ] && grep -q 'sqlx migrate run' '$CALLS' && grep -q 'migrations: applied' '$TMP/out'"
run migrate; check "migrate again: already applied" has "migrations: already applied" "$TMP/out"
world; run access; check "access alone: checks, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'group novarc: already exists' '$TMP/out' && ! grep -q sqlx '$CALLS'"
world; run aws; check "aws alone: creates .aws and logs in, no migration or database call" bash -c "[ '$RC' -eq 0 ] && test -d '$NH/.aws' && grep -q 'logged in as novarc' '$TMP/out' && ! grep -q 'sqlx\|local-install' '$CALLS'"
RB="$TMP/opt/novarc/catalog/catalog-sync"; export RB
mkdeb() { mkdir -p "$C/target/debian" "$C/target/release"; echo deb >"$C/target/debian/novarc-catalog-sync_0.1.0_amd64.deb"; echo deb >"$C/target/debian/novarc-catalog-server_0.1.0_amd64.deb"; echo built-binary >"$C/$SYNC_REL"; echo server-binary >"$C/$SRV_REL"; echo 0.1.0 >"$FAKE/debver"; cp "$C/$SYNC_REL" "$FAKE/installed_bin"; cp "$C/$SRV_REL" "$FAKE/installed_srv"; }
SYNC_REL=target/release/catalog-sync
SRV_REL=target/release/catalog-server
SRVB="$TMP/opt/novarc/catalog/catalog-server"
world; run install
check "install without a package: exit 1, names the build command" bash -c "[ '$RC' -eq 1 ] && grep -q 'build --deb' '$TMP/out' && ! grep -q apt-get '$CALLS'"
world; mkdeb; run install; : >"$CALLS"; touch "$FAKE/other_files"; run install
check "install: same version and binary, another file changed: installed again" bash -c "[ '$RC' -eq 0 ] && grep -q 'apt-get .*--reinstall' '$CALLS'"
world; mkdeb; run install
check "install: apt-get install of the built package through sudo" bash -c "[ '$RC' -eq 0 ] && grep -q 'sudo apt-get -o DPkg::Lock::Timeout=120 install -y $C/target/debian/novarc-catalog-sync_0.1.0_amd64.deb' '$CALLS' && grep -q 'package: installed novarc-catalog-sync 0.1.0' '$TMP/out'"
run install
check "install again: both packages already installed, no new apt-get" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c 'package: already installed' '$TMP/out') -eq 2 ] && [ \$(grep -c '^apt-get .*install' '$CALLS') -eq 2 ]"
echo changed-binary >"$C/$SYNC_REL"; run install
check "same version, different binary: reinstalled with --reinstall" bash -c "grep -q 'apt-get -o DPkg::Lock::Timeout=120 install -y --reinstall' '$CALLS'"
world; mkdeb; echo 0.0.9 >"$FAKE/pkgver"; run install
check "older version installed: upgraded without --reinstall" bash -c "grep -q 'apt-get -o DPkg::Lock::Timeout=120 install -y $C' '$CALLS' && ! grep -q -- '--reinstall' '$CALLS'"

# two packages: install and the content check of the server package
world; mkdeb; run install
check "install: both packages installed through apt-get" bash -c "[ '$RC' -eq 0 ] && grep -q 'package: installed novarc-catalog-sync 0.1.0' '$TMP/out' && grep -q 'package: installed novarc-catalog-server 0.1.0' '$TMP/out' && grep -q 'apt-get -o DPkg::Lock::Timeout=120 install -y $C/target/debian/novarc-catalog-server_0.1.0_amd64.deb' '$CALLS'"
echo changed-server >"$C/$SRV_REL"; run install
check "install: a changed server binary reinstalls only the server package" bash -c "grep -q 'apt-get -o DPkg::Lock::Timeout=120 install -y --reinstall $C/target/debian/novarc-catalog-server' '$CALLS' && grep -q 'package: already installed (novarc-catalog-sync' '$TMP/out'"
world; mkdeb; rm -f "$C/target/debian/novarc-catalog-server_0.1.0_amd64.deb"; run install
check "install without the server package: exit 1, names the build command" bash -c "[ '$RC' -eq 1 ] && grep -q 'no novarc-catalog-server package' '$TMP/out' && grep -q 'build --deb' '$TMP/out'"

world; run build --deb
check "build --deb: cargo deb for both packages" bash -c "[ '$RC' -eq 0 ] && grep -q 'cargo deb -p catalog-sync' '$CALLS' && grep -q 'cargo deb -p catalog-server' '$CALLS'"
check "build --deb: prints both package paths" bash -c "grep -q 'package: .*novarc-catalog-sync_0.1.0_amd64.deb' '$TMP/out' && grep -q 'package: .*novarc-catalog-server_0.1.0_amd64.deb' '$TMP/out'"
check "build --deb: the content check passes" bash -c "grep -q 'package content: files and modes match (20 files)' '$TMP/out' && grep -q 'package content: postinst present, sh -n passes' '$TMP/out' && grep -q 'package content: postrm present, sh -n passes' '$TMP/out' && grep -q 'package content: prerm present, sh -n passes' '$TMP/out' && grep -q 'package content: no denied file name or text' '$TMP/out'"

world; echo "-rwxr-xr-x root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server" >"$FAKE/deb.list"; run build --deb
check "content check: a missing file fails the build" bash -c "[ '$RC' -eq 1 ] && grep -q 'files differ from SERVER_DEB_FILE' '$TMP/out'"
world; printf '%s\n' "-rwxr-xr-x root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server.toml" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./usr/lib/systemd/system/novarc-catalog-server.service" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./usr/share/doc/novarc-catalog-server/copyright" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./etc/extra" >"$FAKE/deb.list"; run build --deb
check "content check: an extra file fails the build" bash -c "[ '$RC' -eq 1 ] && grep -q 'files differ' '$TMP/out'"
world; printf '%s\n' "-rwxr-xr-x root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server" "-rwxr-xr-x root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server.toml" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./usr/lib/systemd/system/novarc-catalog-server.service" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./usr/share/doc/novarc-catalog-server/copyright" >"$FAKE/deb.list"; run build --deb
check "content check: a wrong mode fails the build" bash -c "[ '$RC' -eq 1 ] && grep -q 'files differ' '$TMP/out'"
world; printf '%s\n' "-rwsr-xr-x root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./opt/novarc/catalog/catalog-server.toml" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./usr/lib/systemd/system/novarc-catalog-server.service" "-rw-r--r-- root/root 1 2026-12-17 10:00 ./usr/share/doc/novarc-catalog-server/copyright" >"$FAKE/deb.list"; run build --deb
check "content check: a setuid binary fails the build" bash -c "[ '$RC' -eq 1 ] && grep -q 'files differ' '$TMP/out'"

world; mkdir -p "$FAKE/ctl"; printf '#!/bin/sh\necho ok\n' >"$FAKE/ctl/postinst"; run build --deb
check "content check: a missing maintainer script fails" bash -c "[ '$RC' -eq 1 ] && grep -q 'no maintainer script postrm' '$TMP/out'"
world; mkdir -p "$FAKE/ctl"; printf '#!/bin/sh\nif then\n' >"$FAKE/ctl/postinst"; printf '#!/bin/sh\necho ok\n' >"$FAKE/ctl/postrm"; run build --deb
check "content check: sh -n failure on a maintainer script fails" bash -c "[ '$RC' -eq 1 ] && grep -q 'sh -n fails on postinst' '$TMP/out'"

world; mkdir -p "$FAKE/xtree/opt/novarc/catalog" "$FAKE/xtree/usr/lib/systemd/system" "$FAKE/xtree/etc/novarc/catalog"; echo b >"$FAKE/xtree/opt/novarc/catalog/catalog-server"; echo c >"$FAKE/xtree/opt/novarc/catalog/catalog-server.toml"; echo u >"$FAKE/xtree/usr/lib/systemd/system/novarc-catalog-server.service"; echo k >"$FAKE/xtree/etc/novarc/catalog/jwt.pem"; run build --deb
check "content check: a key file name fails the build" bash -c "[ '$RC' -eq 1 ] && grep -q 'jwt.pem matches the denied pattern' '$TMP/out'"
world; mkdir -p "$FAKE/xtree/opt/novarc/catalog" "$FAKE/xtree/usr/lib/systemd/system"; echo b >"$FAKE/xtree/opt/novarc/catalog/catalog-server"; echo 'url = "postgres://x"' >"$FAKE/xtree/opt/novarc/catalog/catalog-server.toml"; echo u >"$FAKE/xtree/usr/lib/systemd/system/novarc-catalog-server.service"; run build --deb
check "content check: a database URL in a shipped file fails the build" bash -c "[ '$RC' -eq 1 ] && grep -q \"catalog-server.toml holds the denied text 'postgres://'\" '$TMP/out'"
world; mkdir -p "$FAKE/xtree/opt/novarc/catalog" "$FAKE/xtree/usr/lib/systemd/system"; echo "binary has password and PRIVATE KEY" >"$FAKE/xtree/opt/novarc/catalog/catalog-server"; echo c >"$FAKE/xtree/opt/novarc/catalog/catalog-server.toml"; echo u >"$FAKE/xtree/usr/lib/systemd/system/novarc-catalog-server.service"; run build --deb
check "content check: denied text inside the binary alone does not fail" bash -c "[ '$RC' -eq 0 ]"
world; mkdir -p "$FAKE/xtree/opt/novarc/catalog/catalog-install.d" "$FAKE/xtree/usr/lib/systemd/system"; echo b >"$FAKE/xtree/opt/novarc/catalog/catalog-server"; echo c >"$FAKE/xtree/opt/novarc/catalog/catalog-server.toml"; echo u >"$FAKE/xtree/usr/lib/systemd/system/novarc-catalog-server.service"; echo 'url=postgres://$USER@$HOST/db; password from stdin' >"$FAKE/xtree/opt/novarc/catalog/catalog-install.d/database.sh"; echo 'password' >"$FAKE/xtree/opt/novarc/catalog/scram-verifier.py"; run build --deb
check "content check: installer files may name postgres:// and password" bash -c "[ '$RC' -eq 0 ]"
world; mkdir -p "$FAKE/xtree/opt/novarc/catalog/catalog-install.d" "$FAKE/xtree/usr/lib/systemd/system"; echo b >"$FAKE/xtree/opt/novarc/catalog/catalog-server"; echo c >"$FAKE/xtree/opt/novarc/catalog/catalog-server.toml"; echo u >"$FAKE/xtree/usr/lib/systemd/system/novarc-catalog-server.service"; echo 'PRIVATE KEY' >"$FAKE/xtree/opt/novarc/catalog/catalog-install.d/database.sh"; run build --deb
check "content check: the installer exemption keeps PRIVATE KEY denied" bash -c "[ '$RC' -eq 1 ] && grep -q \"database.sh holds the denied text 'PRIVATE KEY'\" '$TMP/out'"
world; mkdir -p "$FAKE/xtree/opt/novarc/catalog/catalog-install.d" "$FAKE/xtree/usr/lib/systemd/system"; echo b >"$FAKE/xtree/opt/novarc/catalog/catalog-server"; echo c >"$FAKE/xtree/opt/novarc/catalog/catalog-server.toml"; echo u >"$FAKE/xtree/usr/lib/systemd/system/novarc-catalog-server.service"; echo 'postgres://x' >"$FAKE/xtree/opt/novarc/catalog/scram-verifier.py"; run build --deb
check "content check: scram-verifier.py stays denied for postgres://" bash -c "[ '$RC' -eq 1 ] && grep -q \"scram-verifier.py holds the denied text 'postgres://'\" '$TMP/out'"

# novarc AWS credentials: only .aws is created in the home, nothing else is touched
AWSD="$NH/.aws"
world; SUMBEFORE="$(cat "$NH/configure")"; run init
check "aws: .aws created novarc:novarc 770 through sudo install" bash -c "grep -q 'sudo install -d -o novarc -g novarc -m 770 $AWSD' '$CALLS' && [ \"\$(cat '$FAKE/meta/'\$(printf %s '$AWSD' | tr / _))\" = '770 novarc:novarc' ]"
check "aws: config installed novarc:novarc 660" bash -c "[ \"\$(cat '$FAKE/meta/'\$(printf %s '$AWSD/config' | tr / _))\" = '660 novarc:novarc' ]"
check "aws: config holds the session and both profiles, copied from the owner's config" bash -c "grep -q '^\[sso-session novarc\]' '$AWSD/config' && grep -q '^\[profile ota3-dev\]' '$AWSD/config' && grep -q '^\[profile ota3-prod\]' '$AWSD/config' && grep -q 'sso_account_id = 778068857739' '$AWSD/config' && ! grep -q 'profile other' '$AWSD/config'"
check "aws: nothing else in the novarc home changed" bash -c "[ \"\$(cat '$NH/configure')\" = 'robot-id-and-secret' ] && [ \"\$(ls -A '$NH' | tr '\n' ' ')\" = '.aws configure ' ] && ! grep -E 'sudo (chmod|chown|rm)' '$CALLS' | grep -q '$NH'"
check "aws: the home itself is never installed over or re-owned" bash -c "! grep -E 'install.* $NH\$' '$CALLS'"
check "aws: login is device-code, as novarc, with HOME of the novarc home" bash -c "grep -q 'sudo -u novarc env .* HOME=$NH aws sso login --use-device-code --no-browser --profile ota3-dev' '$CALLS' && grep '^aws sso login' '$CALLS' | head -1 | grep -q 'HOME=$NH'"
check "aws: the owner's own aws is never called" bash -c "! grep -E '^aws ' '$CALLS' | grep -vq 'HOME=$NH'"
: >"$CALLS"; run init
check "init again: dir and config already, no install, no login" bash -c "[ '$RC' -eq 0 ] && grep -q 'aws: $AWSD: already exists' '$TMP/out' && grep -q 'config: already has the profiles' '$TMP/out' && ! grep -q 'sudo install -d' '$CALLS' && ! grep -q 'sso login' '$CALLS'"
world; printf '[profile ota3-dev]\nold = 1\n' >/dev/null; mkdir -p "$AWSD"; printf '770 novarc:novarc\n' >"$FAKE/meta/$(printf '%s' "$AWSD" | tr / _)"; printf 'stale\n' >"$AWSD/config"; printf '660 novarc:novarc\n' >"$FAKE/meta/$(printf '%s' "$AWSD/config" | tr / _)"; run init
check "stale config: backed up, rewritten" bash -c "ls '$AWSD' | grep -q 'config.bak-' && grep -q 'ota3-prod' '$AWSD/config'"
world; printf '700 owner:owner\n' >"$FAKE/meta/$(printf '%s' "$NH" | tr / _)"; run init
check "home not traversable for the group or others: exit 1, nothing created or changed" bash -c "[ '$RC' -eq 1 ] && grep -q 'cannot traverse' '$TMP/out' && grep -q 'not changed by this script' '$TMP/out' && ! test -e '$AWSD' && ! grep -q 'sudo chmod' '$CALLS'"
world; printf '750 owner:other\n' >"$FAKE/meta/$(printf '%s' "$NH" | tr / _)"; run init
check "home owned by another group without o+x: exit 1" bash -c "[ '$RC' -eq 1 ] && ! test -e '$AWSD'"
world; printf '750 novarc:novarc\n' >"$FAKE/meta/$(printf '%s' "$NH" | tr / _)"; run init
check "home 750 novarc:novarc: both traverse (group x), .aws created" bash -c "[ '$RC' -eq 0 ] && test -d '$AWSD'"
world; rm -rf "${NH:?}"; run init
check "no novarc home: exit 1, not created" bash -c "[ '$RC' -eq 1 ] && grep -q 'does not exist; it is not created' '$TMP/out' && ! test -e '$NH'"
world; rm -f "$FAKE/user"; run init
check "no novarc user yet: AWS setup and login deferred, exit 0, nothing created" bash -c "[ '$RC' -eq 0 ] && grep -q 'deferred' '$TMP/out' && ! test -e '$AWSD' && ! grep -q 'sso login' '$CALLS'"
world; grep -v 'ota3-prod' "$OWNERCFG" | sed '/^sso_account_id = 130361465534/d;/^sso_role_name = ReadOnlyAccess/d' >"$TMP/o2"; cp "$TMP/o2" "$OWNERCFG"; run init
check "profile missing in the owner's config: exit 1 naming it, no config written" bash -c "[ '$RC' -eq 1 ] && grep -q '\[profile ota3-prod\] is not in' '$TMP/out' && ! test -e '$AWSD/config'"
world; mkdir -p "$AWSD"; printf '700 owner:owner\n' >"$FAKE/meta/$(printf '%s' "$AWSD" | tr / _)"; run init
check "existing .aws with another mode: reported, not changed" bash -c "[ '$RC' -eq 1 ] && grep -q 'aws directory: is 700 owner:owner' '$TMP/out' && ! grep -q 'sudo chmod' '$CALLS'"
world; ln -s "$TMP/elsewhere" "$AWSD"; run init
check ".aws as a symbolic link: refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'symbolic link' '$TMP/out'"
rm -f "$AWSD"
world; touch "$FAKE/installed"; run status
check "status: user novarc missing is said, exit 0" bash -c "world_u=1; true"
world; rm -f "$FAKE/user"; run status
check "status without the user: says so, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'user novarc does not exist yet' '$TMP/out'"

# access checks
world; run init
check "access: group and user reported" bash -c "grep -q 'group novarc: already exists' '$TMP/out' && grep -q 'user novarc: already exists' '$TMP/out'"
check "access: member of the group, active in the session" bash -c "grep -q 'owner: already a member of novarc' '$TMP/out' && grep -q 'novarc is active in this session' '$TMP/out'"
check "access: directory, secrets and env checked, no ACL" bash -c "grep -c 'no extended ACL' '$TMP/out' | grep -qx 5 && grep -q 'directory: already root:novarc mode 751' '$TMP/out'"
check "access: nothing changed when all is right" bash -c "! test -e '$FAKE/usermod.log'"
check "access: runs before the migrations" bash -c "grep -n 'install-prerequisites\|getfacl\|sqlx' '$CALLS' | head -3 | cut -d: -f2 | head -3 | tr '\n' '|' | grep -q '^install-prerequisites'"
world; : >"$FAKE/members"; run init
check "owner not in the group: added with sudo usermod -aG" bash -c "grep -qx 'novarc.*' /dev/null || { grep -q 'sudo usermod -aG novarc owner' '$CALLS' && grep -q 'owner: added to novarc' '$TMP/out'; }"
run init
check "after adding: already a member on the next run" has "owner: already a member of novarc" "$TMP/out"
world; echo "owner" >"$FAKE/idg"; run init
check "member but session stale: says new login needed, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'member, new login needed' '$TMP/out'"
world; rm -f "$FAKE/user"; run init
check "no novarc user yet: not an error, the package creates it" bash -c "[ '$RC' -eq 0 ] && grep -q 'user novarc: not yet' '$TMP/out'"
world; rm -f "$FAKE/group"; run init
check "group missing: exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'group novarc is missing' '$TMP/out'"
world; printf '644 root:root\n' >"$FAKE/meta/$(printf '%s' "$ETC/DB.secrets" | tr / _)"; run init
check "wrong file mode and group: exit 1, names both" bash -c "[ '$RC' -eq 1 ] && grep -q 'secrets file: is 644 root:root, expected 640 root:novarc' '$TMP/out'"
world; printf 'user::rw-\nuser:alice:rw-\ngroup::r--\t\t#effective:---\nmask::---\nother::---\n' >"$FAKE/facl/$(printf '%s' "$ETC/catalog.env" | tr / _)"; run init
check "ACL with a mask that removes group read: exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'extended ACL present' '$TMP/out'"
world; printf 'user::rw-\ngroup::r--\t\t#effective:r--\nmask::r--\nother::---\n' >"$FAKE/facl/$(printf '%s' "$ETC/catalog.env" | tr / _)"; run init
check "ACL that keeps group read: reported, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'extended ACL present' '$TMP/out'"
world; touch "$FAKE/noacl_tool"; run init
check "getfacl failing: exit 1, says so" bash -c "[ '$RC' -eq 1 ]"

world; run status
check "status not installed: exit 0" test "$RC" -eq 0
check "status: service not installed, cleanly" has "service: not installed" "$TMP/out"
check "status: timer not installed" has "timer: not installed" "$TMP/out"
check "status: binary not built" has "binary: not built" "$TMP/out"
check "status: aws per profile" bash -c "grep -q 'aws ota3-dev: novarc is not logged in' '$TMP/out' && grep -q 'aws ota3-prod: novarc is not logged in' '$TMP/out'"
check "status: makes no login" bash -c "! grep -q 'sso login' '$CALLS'"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; echo failed >"$FAKE/state"; echo exit-code >"$FAKE/result"; run status
check "status shows a failed first run clearly" has "last run FAILED (state failed, result exit-code)" "$TMP/out"
check "status shows aws logged in" has "aws ota3-prod: logged in" "$TMP/out"
world; touch "$FAKE/installed"; echo inactive >"$FAKE/state"; echo success >"$FAKE/result"; mkdir -p "$TMP/run/timer.d"; touch "$TMP/run/timer.d/dev.conf"; run status
check "status healthy service" has "service: inactive (last result success)" "$TMP/out"
check "status shows the dev interval override" has "development override active" "$TMP/out"
check "status: timer enabled state, no warning when enabled" bash -c "grep -q 'timer: enabled, ' '$TMP/out' && ! grep -q 'reinstall the package' '$TMP/out'"
check "status: last run never when the timer has not fired" has "last: never" "$TMP/out"
check "status: interval value and the override label" has "timer: interval 1h (development override active" "$TMP/out"
world; touch "$FAKE/installed" "$FAKE/disabled"; echo "Tue 2026-12-08 12:00:00 MST" >"$FAKE/lasttrigger"; echo 30s >"$FAKE/interval"; run status
check "status: a disabled timer is shown and warned about" bash -c "grep -q 'timer: disabled, ' '$TMP/out' && grep -q 'timer: disabled; the package enables it at install, reinstall the package to fix' '$TMP/out'"
check "status: last run time shown" has "last: Tue 2026-12-08 12:00:00 MST" "$TMP/out"
check "status: packaged default interval labelled" has "timer: interval 30s (packaged default)" "$TMP/out"

world; run start
check "start not installed: exit 0, says so" bash -c "[ '$RC' -eq 0 ] && grep -q 'not installed' '$TMP/out' && ! grep -q 'systemctl start' '$CALLS'"
world; touch "$FAKE/installed"; run start
check "start: AWS login first, then starts the timer" bash -c "[ '$RC' -eq 0 ] && grep -nE 'sso login|systemctl start' '$CALLS' | head -1 | grep -q 'sso login' && grep -q 'systemctl start novarc-catalog-sync.timer' '$CALLS'"
check "start: never enables the timer" bash -c "! grep -qE 'systemctl (enable|disable)' '$CALLS'"
check "start: reset-failed runs before the start" bash -c "grep -nE 'reset-failed|systemctl start' '$CALLS' | head -1 | grep -q 'reset-failed'"
check "start: enabled timer gives no warning" hasnt "reinstall the package" "$TMP/out"
run start
check "start again: already running" has "timer: already running" "$TMP/out"
world; touch "$FAKE/installed" "$FAKE/disabled"; run start
check "start with a disabled timer: warns, names the reinstall, still starts, never enables" bash -c "[ '$RC' -eq 0 ] && grep -q 'package enables it at install, reinstall the package' '$TMP/out' && grep -q 'systemctl start novarc-catalog-sync.timer' '$CALLS' && ! grep -qE 'systemctl (enable|disable)' '$CALLS'"
world; touch "$FAKE/installed" "$FAKE/needreload"; run start
check "start with changed unit files: daemon-reload first, verified" bash -c "[ '$RC' -eq 0 ] && grep -nE 'daemon-reload|systemctl start' '$CALLS' | head -1 | grep -q 'daemon-reload' && grep -q 'daemon-reload (created)' '$TMP/out'"
world; touch "$FAKE/installed" "$FAKE/needreload" "$FAKE/fail_reload"; run start
check "start: daemon-reload that does not clear the flag: exit 1, timer not started" bash -c "[ '$RC' -eq 1 ] && ! grep -q 'systemctl start' '$CALLS'"
world; touch "$FAKE/installed"; run start
check "start without a pending reload: says already loaded, no daemon-reload" bash -c "grep -q 'unit files already loaded' '$TMP/out' && ! grep -q 'daemon-reload' '$CALLS'"
world; touch "$FAKE/installed"; echo failed >"$FAKE/state"; run start
check "start after a failed run: failed state cleared first" bash -c "grep -q 'failed state cleared' '$TMP/out' && ! test -e '$FAKE/state'"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; run start --interval 30s
D="$TMP/run/timer.d/dev.conf"
check "interval 30s: drop-in text exact" bash -c "[ \"\$(cat '$D')\" = \"\$(printf '[Timer]\nOnUnitActiveSec=\nOnUnitActiveSec=30s\nRandomizedDelaySec=0')\" ]"
check "interval: written to a temp file and renamed into place, root:root 0644" bash -c "grep -q 'sudo install -m 0644 -o root -g root .* $D.new' '$CALLS' && grep -q 'sudo mv -f $D.new $D' '$CALLS' && ! test -e '$D.new'"
check "interval: daemon-reload ran" has "systemctl daemon-reload" "$CALLS"
: >"$CALLS"; run start --interval 30s
check "same interval again: already, no reload" bash -c "grep -q 'interval: already 30s' '$TMP/out' && ! grep -q daemon-reload '$CALLS'"
run start --interval 1min
check "interval 1min rewrites the drop-in" has "OnUnitActiveSec=1min" "$D"
run start --interval default
check "interval default removes the drop-in" bash -c "! test -e '$D' && grep -q 'packaged default' '$TMP/out'"
run start --interval default
check "interval default again: already" has "already the packaged default" "$TMP/out"
for bad in 5min 0 "30s;rm" ""; do run start --interval "$bad"; check "interval '$bad' refused: exit 2" test "$RC" -eq 2; done
check "refused interval: nothing written" bash -c "! test -e '$D'"
run start --x; check "start: unknown option exit 2" test "$RC" -eq 2

world; run stop
check "stop not installed: exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'not installed' '$TMP/out'"
world; touch "$FAKE/installed" "$FAKE/active" "$FAKE/svc_active"; run stop
check "stop: service first, then timer; no disable" bash -c "[ \"\$(tr '\n' '|' <'$FAKE/order.log')\" = 'stop service|stop timer|' ] && ! grep -q 'disable' '$CALLS' && grep -q 'service: stopped' '$TMP/out' && grep -q 'timer: stopped' '$TMP/out'"
run stop
check "stop again: already stopped, both" bash -c "grep -q 'service: already stopped' '$TMP/out' && grep -q 'timer: already stopped' '$TMP/out'"
world; touch "$FAKE/installed" "$FAKE/active" "$FAKE/svc_active" "$FAKE/fail_stop_service"; run stop
check "stop: a failing service stop still stops the timer, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'stop timer' '$FAKE/order.log' && grep -q 'could not stop novarc-catalog-sync.service' '$TMP/out'"

world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; run restart
check "restart: exit 0; reset-failed, restart of the service, start of the timer in that order" bash -c "[ '$RC' -eq 0 ] && [ \"\$(grep -E '^systemctl (reset-failed|restart|start novarc-catalog-sync.timer)' '$CALLS' | awk '{print \$2}' | tr '\n' ' ')\" = 'reset-failed restart start ' ]"
check "restart: AWS login first" bash -c "grep -nE 'sso login|systemctl restart' '$CALLS' | head -1 | grep -q 'sso login' || grep -q 'aws sts' '$CALLS'"
check "restart: the timer is started, never restarted" bash -c "! grep -q 'restart novarc-catalog-sync.timer' '$CALLS' && grep -q 'timer: active' '$TMP/out'"
check "restart: never enables or disables" bash -c "! grep -qE 'systemctl (enable|disable)' '$CALLS'"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod" "$FAKE/fail_unit"; run restart
check "restart with a failing run: exit 1, timer still started" bash -c "[ '$RC' -eq 1 ] && grep -q 'restarted run failed' '$TMP/out' && grep -q 'systemctl start novarc-catalog-sync.timer' '$CALLS'"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; run restart --interval 30s
check "restart --interval: drop-in written, reload, then the restart" bash -c "[ '$RC' -eq 0 ] && grep -q 'OnUnitActiveSec=30s' '$D' && grep -nE 'daemon-reload|systemctl restart' '$CALLS' | head -1 | grep -q daemon-reload"
run restart --interval 5min; check "restart bad interval: exit 2" test "$RC" -eq 2
run restart --x; check "restart unknown option: exit 2" test "$RC" -eq 2
world; run restart
check "restart not installed: exit 0, nothing restarted" bash -c "[ '$RC' -eq 0 ] && grep -q 'not installed' '$TMP/out' && ! grep -q 'systemctl restart' '$CALLS'"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod" "$FAKE/disabled"; run restart
check "restart with a disabled timer: warns, never enables" bash -c "grep -q 'reinstall the package' '$TMP/out' && ! grep -qE 'systemctl (enable|disable)' '$CALLS'"

world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; echo inv42 >"$FAKE/invocation"; run trigger
check "trigger: exit 0, systemd start of the service, success reported" bash -c "[ '$RC' -eq 0 ] && grep -q 'systemctl start novarc-catalog-sync.service' '$CALLS' && grep -q 'service result success (exit 0)' '$TMP/out'"
check "trigger: AWS login before, reset-failed before the start" bash -c "grep -nE 'reset-failed|systemctl start novarc-catalog-sync.service' '$CALLS' | head -1 | grep -q reset-failed"
check "trigger: only that invocation's journal lines" bash -c "grep -q 'journalctl _SYSTEMD_INVOCATION_ID=inv42 --no-pager' '$CALLS' && grep -q 'journal line' '$TMP/out' && ! grep -q 'journalctl -u' '$CALLS'"
check "trigger: the timer is not touched" bash -c "! grep -q 'timer' <(grep '^systemctl \(start\|stop\|restart\)' '$CALLS')"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod" "$FAKE/fail_unit"; run trigger
check "trigger with a failing unit: exit 1, result and exit code shown, journal shown" bash -c "[ '$RC' -eq 1 ] && grep -q 'service FAILED (result exit-code, exit 3)' '$TMP/out' && grep -q 'journal line' '$TMP/out'"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod" "$FAKE/limit_hit"; echo failed >"$FAKE/state"; run trigger
check "trigger after a failed run: reset-failed lets the start through" bash -c "[ '$RC' -eq 0 ] && grep -q 'failed state cleared' '$TMP/out' && test -s '$FAKE/service.runs'"
world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod" "$FAKE/needreload"; run trigger
check "trigger with changed unit files: daemon-reload first" bash -c "grep -nE 'daemon-reload|systemctl start novarc-catalog-sync.service' '$CALLS' | head -1 | grep -q daemon-reload"
world; run trigger
check "trigger not installed: exit 0, nothing started" bash -c "[ '$RC' -eq 0 ] && grep -q 'not installed' '$TMP/out' && ! grep -q 'systemctl start' '$CALLS'"
world; touch "$FAKE/installed"; run trigger
check "trigger without the AWS login: login first (device code), fails when it fails" bash -c "grep -q 'sso login' '$CALLS'"

world; echo "newest line" >"$C/logs/catalog-sync_2026-09-03.log"; echo "old" >"$C/logs/catalog-sync_2026-09-02.log"; echo "legacy" >"$C/logs/catalog-sync.log"; echo "rotated" >"$C/logs/catalog-sync.1.log"; touch -d '2020-01-01' "$C/logs/catalog-sync_2026-09-03.log"; touch "$FAKE/installed"; run logs --lines 5
check "logs: file of the latest day by its name shown (not by mtime); older day, catalog-sync.log and .1 not" bash -c "grep -q 'newest line' '$TMP/out' && ! grep -qx 'old' '$TMP/out' && ! grep -qx 'legacy' '$TMP/out' && ! grep -qx 'rotated' '$TMP/out'"
check "logs: journal of the unit shown" bash -c "grep -q 'journal line' '$TMP/out' && grep -q 'journalctl -u novarc-catalog-sync.service -n 5' '$CALLS'"
: >"$CALLS"; run logs --files-only; check "logs --files-only: no journal call" bash -c "! grep -q journalctl '$CALLS'"
run logs --journal-only; check "logs --journal-only: no file section" bash -c "! grep -q 'newest line' '$TMP/out' && grep -q 'journal line' '$TMP/out'"
world; run logs
check "logs not installed: clean messages, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'journal: not installed' '$TMP/out' && grep -q 'no catalog-sync_YYYY-MM-DD.log file' '$TMP/out'"
run logs --lines x; check "logs bad --lines: exit 2" test "$RC" -eq 2
world; mkdir -p "$TMP/syslog"; echo "system file line" >"$TMP/syslog/catalog-sync_2026-09-03.log"; run logs --files-only
check "logs reads the packaged log directory too" has "system file line" "$TMP/out"

world; touch "$FAKE/installed" "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; run logout
check "logout: exit 0, one aws sso logout as novarc, every profile logged out, created" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c '^aws sso logout' '$CALLS') -eq 1 ] && grep -q 'sudo -u novarc env' '$CALLS' && grep -q 'logged out of every profile (ota3-dev ota3-prod' '$TMP/out' && ! test -e '$FAKE/login_ota3-dev' && ! test -e '$FAKE/login_ota3-prod'"
check "logout: ambient AWS keys unset" bash -c "! grep -q AMBIENT '$CALLS'"
: >"$CALLS"; run logout
check "logout again: already logged out, no second aws sso logout" bash -c "[ '$RC' -eq 0 ] && grep -q 'already logged out' '$TMP/out' && ! grep -q 'sso logout' '$CALLS'"
world; touch "$FAKE/login_ota3-dev"; run logout; world; touch "$FAKE/login_ota3-prod"; run logout
check "logout with only one profile logged in: still one logout" bash -c "[ '$RC' -eq 0 ] && grep -q 'logged out of every profile' '$TMP/out'"
world; rm -f "$FAKE/user"; run logout
check "logout without the service user: nothing to do, exit 0, no aws call" bash -c "[ '$RC' -eq 0 ] && grep -q 'does not exist yet' '$TMP/out' && ! grep -q '^aws' '$CALLS'"
run logout --x; check "logout with an option: exit 2" test "$RC" -eq 2

IC="$ETC/catalog-sync.toml"; IMETA="$FAKE/meta/$(printf '%s' "$IC" | tr / _)"
world; mkinstalled; cp "$IC" "$TMP/before.toml"; run config
check "config: exit 0, five lines added" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c '^aws_profile' '$IC') -eq 5 ] && grep -q '5 aws_profile line(s) added' '$TMP/out'"
check "config: ota3-dev on unstable-packages and artifacts.dev, ota3-prod on the other three" bash -c "diff <(awk '/^\\[/{t=\$0;k=\"\"} /^key =/{k=\$3} /^aws_profile/{print (k!=\"\"?k:t), \$3}' '$IC') <(printf '%s\n' '\"unstable-packages\" \"ota3-dev\"' '\"staging-packages\" \"ota3-prod\"' '\"prod-packages\" \"ota3-prod\"' '[artifacts.dev] \"ota3-dev\"' '[artifacts.prod] \"ota3-prod\"')"
check "config: every other line is unchanged, in order" bash -c "diff <(grep -v '^aws_profile' '$IC') '$TMP/before.toml'"
check "config: backup written with the old content" bash -c "ls '$ETC'/catalog-sync.toml.bak-* | wc -l | grep -qx 1 && cmp -s \$(ls '$ETC'/catalog-sync.toml.bak-*) '$TMP/before.toml'"
check "config: file stays root:novarc 640" has "640 root:novarc" "$IMETA"
run config
check "config again: already, no second backup, file unchanged" bash -c "[ '$RC' -eq 0 ] && grep -q 'already has the aws_profile lines' '$TMP/out' && [ \$(ls '$ETC'/catalog-sync.toml.bak-* | wc -l) -eq 1 ] && [ \$(grep -c '^aws_profile' '$IC') -eq 5 ]"

world; mkinstalled; sed -i '0,/^bucket = "novarc-repo-unstable-dev"/s//&\naws_profile = "custom"/' "$IC"; run config
check "config: an existing different aws_profile is kept and reported" bash -c "[ '$RC' -eq 0 ] && grep -q 'aws_profile = \"custom\"' '$IC' && ! grep -q 'ota3-dev\"' <(awk '/unstable-packages/,/^stage/' '$IC') && grep -q 'left as it is' '$TMP/out' && [ \$(grep -c '^aws_profile' '$IC') -eq 5 ]"

world; run config
check "config: config not installed yet: deferred, exit 0, nothing written" bash -c "[ '$RC' -eq 0 ] && grep -q 'deferred' '$TMP/out' && ! test -e '$IC'"
world; mkinstalled; rm -f "$C/config/catalog-sync.toml"; run config
check "config: repo config missing: exit 1" test "$RC" -eq 1
world; mkinstalled; ROBOT_T='\n[robot_data.swr-test]\nbucket = "novarc-data-us-west-2-swr-test"\naws_profile = "swr-test"\n\n[robot_data.cat-prod]\nbucket = "novarc-data-us-west-2-cat-prod"\naws_profile = "cat-prod"\n'
printf "$ROBOT_T" >>"$C/config/catalog-sync.toml"; printf '\n[robot_data.swr-test]\nbucket = "novarc-data-us-west-2-swr-test"\n\n[robot_data.cat-prod]\nbucket = "novarc-data-us-west-2-cat-prod"\n' >>"$IC"; cp "$IC" "$TMP/before.toml"; run config
check "config: robot_data tables get their aws_profile (id robot_data:KEY), seven lines in all" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c '^aws_profile' '$IC') -eq 7 ] && grep -q '7 aws_profile line(s) added' '$TMP/out' && diff <(awk '/^\\[robot_data/{t=\$0} /^aws_profile/&&t!=\"\"{print t, \$3}' '$IC') <(printf '%s\n' '[robot_data.swr-test] \"swr-test\"' '[robot_data.cat-prod] \"cat-prod\"')"
check "config: robot_data lines sit right after the bucket line, other lines unchanged" bash -c "diff <(grep -v '^aws_profile' '$IC') '$TMP/before.toml' && grep -A1 'swr-test\"\$' '$IC' | grep -q '^aws_profile = \"swr-test\"'"
run config; check "config again with robot_data: already" has "already has the aws_profile lines" "$TMP/out"
RT='\n[robot_data.swr-test]\nbucket = "novarc-data-us-west-2-swr-test"\naws_profile = "ota3-prod"\n\n[robot_data.cat-prod]\nbucket = "novarc-data-us-west-2-cat-prod"\naws_profile = "ota3-prod"\n'
dworld() { world; mkinstalled; printf "$RT" >>"$C/config/catalog-sync.toml"; printf "$RT" | grep -v '^aws_profile' >>"$IC"; sed -i 's/^\(\[robot_data.*\)$/\1/' "$IC"; run config; cp "$IC" "$TMP/pre-deny.toml"; : >"$CALLS"; }
world; mkinstalled; printf "$RT" >>"$C/config/catalog-sync.toml"; cp "$IC" "$TMP/before.toml"; run config
check "config: robot_data tables missing in the installed file are appended, created, backup made" bash -c "[ '$RC' -eq 0 ] && grep -q 'robot_data: 2 table(s) added' '$TMP/out' && [ \$(grep -c '^\\[robot_data' '$IC') -eq 2 ] && grep -q 'novarc-data-us-west-2-cat-prod' '$IC' && cmp -s \$(ls '$ETC'/catalog-sync.toml.bak-* | head -1) '$TMP/before.toml'"
check "config: the old content stays in front, in order; each table has its aws_profile" bash -c "diff <(grep -v '^aws_profile' '$IC' | head -n \$(wc -l <'$TMP/before.toml')) '$TMP/before.toml' && awk '/^\\[robot_data/{t=\$0} /^aws_profile/&&t!=\"\"{print t, \$3}' '$IC' | grep -c 'ota3-prod' | grep -qx 2"
check "config: file stays root:novarc 640" has "640 root:novarc" "$IMETA"
run config; check "config again: robot_data tables already present, nothing appended" bash -c "[ '$RC' -eq 0 ] && grep -q 'already has the robot_data tables' '$TMP/out' && [ \$(grep -c '^\\[robot_data' '$IC') -eq 2 ]"
world; mkinstalled; run config
check "config with no robot_data table in the repository config: says so, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'has no robot_data table' '$TMP/out'"

NT='\n[[release_notes]]\nkey = "unstable"\ntable = "acme-notes"\naws_profile = "ota3-prod"\n'
world; mkinstalled; printf "$RT$NT" >>"$C/config/catalog-sync.toml"; run config
check "config: a missing release_notes table is appended after the robot_data tables, valid TOML" bash -c "[ '$RC' -eq 0 ] && grep -q 'release_notes: 1 table(s) added' '$TMP/out' && grep -q 'robot_data: 2 table(s) added' '$TMP/out' && $PYTHON -c \"import tomllib; d=tomllib.load(open('$IC','rb')); assert d['release_notes']==[{'key':'unstable','table':'acme-notes','aws_profile':'ota3-prod'}] and len(d['robot_data'])==2\""
cp "$IC" "$TMP/notes.toml"; run config
check "config again: the release_notes table is already there, file unchanged" bash -c "[ '$RC' -eq 0 ] && grep -q 'already has the release_notes tables' '$TMP/out' && cmp -s '$IC' '$TMP/notes.toml'"
sed -i '/^\[\[release_notes/,$ {/^aws_profile/d}' "$IC"; run config
check "config: a release_notes table without aws_profile gets it after the table line" cmp -s "$IC" "$TMP/notes.toml"
run deny swr-test --profile ota3-dev; run allow; run prune
check "deny, allow and prune leave the release_notes table alone" bash -c "[ '$RC' -eq 0 ] && cmp -s '$IC' '$TMP/notes.toml'"
world; mkinstalled; run prune
check "prune with no robot_data table anywhere: already, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'already has no stale robot_data table' '$TMP/out'"

world; mkinstalled
printf '\n[robot_data.swr-test]\nbucket = "novarc-data-us-west-2-swr-test"\naws_profile = "swr-test"\n' >>"$C/config/catalog-sync.toml"
printf '\n[robot_data.swr-test]\nbucket = "novarc-data-us-west-2-swr-test"\naws_profile = "swr-test"\n\n[robot_data.swr-staging]\nbucket = "novarc-data-us-west-2-swr-staging"\naws_profile = "swr-staging"\n' >>"$IC"
cp "$IC" "$TMP/before.toml"; run prune
check "prune: exit 0, the stale table named, backup made" bash -c "[ '$RC' -eq 0 ] && grep -q 'prune: 1 robot_data table(s) removed' '$TMP/out' && grep -q 'swr-staging' '$TMP/out'"
check "prune: the stale table is gone" bash -c "! grep -q '\\[robot_data.swr-staging\\]' '$IC' && ! grep -q 'novarc-data-us-west-2-swr-staging' '$IC'"
check "prune: the other robot_data table is untouched" bash -c "grep -A2 '\\[robot_data.swr-test\\]' '$IC' | grep -q 'aws_profile = \"swr-test\"'"
check "prune: every other line is unchanged, in order" bash -c "head -n -3 '$TMP/before.toml' >'$TMP/expected.toml'; diff '$TMP/expected.toml' '$IC'"
check "prune: backup written with the old (stale) content" bash -c "ls '$ETC'/catalog-sync.toml.bak-* | wc -l | grep -qx 1 && cmp -s \$(ls '$ETC'/catalog-sync.toml.bak-*) '$TMP/before.toml'"
check "prune: file stays root:novarc 640" has "640 root:novarc" "$IMETA"
run prune
check "prune again: already, no second backup, file unchanged" bash -c "[ '$RC' -eq 0 ] && grep -q 'already has no stale robot_data table' '$TMP/out' && [ \$(ls '$ETC'/catalog-sync.toml.bak-* | wc -l) -eq 1 ]"

world; mkinstalled; cp "$IC" "$TMP/baseline.toml"
printf '[robot_data.swr-staging]\nbucket = "novarc-data-us-west-2-swr-staging"\naws_profile = "swr-staging"\n' >>"$IC"
run prune
check "prune never touches source or artifacts tables, only robot_data (file returns to the pre-stale baseline)" bash -c "diff '$TMP/baseline.toml' '$IC'"

world; run prune
check "prune: config not installed yet: nothing to prune, exit 0, no file created" bash -c "[ '$RC' -eq 0 ] && grep -q 'nothing to prune' '$TMP/out' && ! test -e '$IC'"
world; mkinstalled; rm -f "$C/config/catalog-sync.toml"; run prune
check "prune: repo config missing: exit 1" test "$RC" -eq 1
world; mkinstalled; run prune --x; check "prune with an option: exit 2" test "$RC" -eq 2

dworld; run deny swr-test
check "deny: exit 0, only the swr-test table gets ota3-dev, backup made, message says allow" bash -c "[ '$RC' -eq 0 ] && grep -q 'robot_data:swr-test now uses profile ota3-dev' '$TMP/out' && diff <(awk '/^\\[robot_data.swr-test/{f=1;next} /^\\[/{f=0} f&&/^aws_profile/{print \$3}' '$IC') <(echo '\"ota3-dev\"') && ! diff -q '$IC' '$TMP/pre-deny.toml' >/dev/null && grep -l -x 'aws_profile = \"ota3-prod\"' '$ETC'/catalog-sync.toml.bak-* >/dev/null"
check "deny: every other line unchanged (one line differs)" bash -c "[ \$(diff '$IC' '$TMP/pre-deny.toml' | grep -c '^<') -eq 1 ]"
check "deny: file stays root:novarc 640" has "640 root:novarc" "$IMETA"
cp "$IC" "$TMP/denied.toml"; run deny swr-test; check "deny again: already, exit 0, file unchanged" bash -c "[ '$RC' -eq 0 ] && grep -q 'already uses profile ota3-dev' '$TMP/out' && cmp -s '$IC' '$TMP/denied.toml'"
run config; check "config after deny leaves the denied profile alone" bash -c "grep -q 'left as it is' '$TMP/out' && awk '/^\\[robot_data.swr-test/{f=1;next} /^\\[/{f=0} f&&/^aws_profile/{print \$3}' '$IC' | grep -q ota3-dev"
run allow; check "allow: the file is as before the deny, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'restored' '$TMP/out' && diff '$IC' '$TMP/pre-deny.toml'"
run allow; check "allow again: already, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'already as in the repository config' '$TMP/out'"
dworld; deny_ok=0; for i in 1 2 3 4 5 6 7 8 9 10; do run deny swr-test; [ "$RC" -ne 0 ] || deny_ok=$((deny_ok + 1)); done
check "deny with the first profile of the config is accepted every time" test "$deny_ok" -eq 10
dworld; run deny swr-test --profile ota3-prod
check "deny with the bucket's own profile: refused, exit 1, file unchanged" bash -c "[ '$RC' -eq 1 ] && grep -q \"bucket's own profile\" '$TMP/out' && diff '$IC' '$TMP/pre-deny.toml'"
dworld; run deny nope; check "deny unknown key: exit 1, file unchanged" bash -c "[ '$RC' -eq 1 ] && grep -q 'no \[robot_data.nope\] table' '$TMP/out' && diff '$IC' '$TMP/pre-deny.toml'"
dworld; run deny swr-test --profile not-in-config; check "deny with a profile outside the sync config: exit 1, file unchanged" bash -c "[ '$RC' -eq 1 ] && grep -q 'not one of the sync config' '$TMP/out' && diff '$IC' '$TMP/pre-deny.toml'"
dworld; run deny; check "deny without a key: exit 2" test "$RC" -eq 2
run deny 'a;b'; check "deny with a bad key: exit 2" test "$RC" -eq 2
run deny a b; check "deny with two keys: exit 2" test "$RC" -eq 2
run allow x; check "allow with an argument: exit 2" test "$RC" -eq 2
world; run deny swr-test; check "deny with no installed config: exit 1" test "$RC" -eq 1

world; mkinstalled; printf 'x = 1\n' >"$IC"; run config
check "config: installed file without sources: exit 1, file unchanged" bash -c "[ '$RC' -eq 1 ] && [ \"\$(cat '$IC')\" = 'x = 1' ]"

world; mkrun; mkinstalled; touch "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod"; run ingest
check "ingest: adds the profile lines before it runs the binary" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c '^aws_profile' '$IC') -eq 5 ] && grep -q '^catalog-sync' '$CALLS'"
world; mkrun; mkinstalled; touch "$FAKE/login_ota3-dev" "$FAKE/login_ota3-prod" "$FAKE/installed"; run start
check "start: adds the profile lines too" bash -c "[ \$(grep -c '^aws_profile' '$IC') -eq 5 ]"
check "config: no command or output carries the database password" bash -c "! grep -q '$PWS' '$CALLS' '$TMP/out'"

world; run test --stage audit
check "audit: PASS row, exit 0, cargo audit --deny warnings in the repository" bash -c "[ '$RC' -eq 0 ] && grep -qE '^PASS +audit' '$TMP/out' && grep -q 'AUDIT_ARGS audit --deny warnings\$' '$FAKE/audit.args'"
check "audit: no other stage ran" bash -c "! grep -qE '^(PASS|FAIL) +(fmt|lint|unit|integration)' '$TMP/out'"
check "audit: ambient AWS keys unset for cargo audit" bash -c "! grep -q AMBIENT '$CALLS' && grep '^cargo audit' '$CALLS' | grep -q 'KEY=unset'"
check "audit: the note says 0 accepted" has "accepted advisories: 0" "$TMP/out"
touch "$FAKE/fail_audit"; run test --stage audit
check "audit finding: FAIL row, exit 1, advisory shown" bash -c "[ '$RC' -eq 1 ] && grep -qE '^FAIL +audit' '$TMP/out' && grep -q 'RUSTSEC-2099-0001' '$TMP/out'"
world; printf '# accepted\nRUSTSEC-2099-0002 | no fix released, only used in tests | review-by 2999-01-01\nRUSTSEC-2099-0003 | vendored, not reachable | review-by 2999-06-30\n' >"$C/audit-accepted.txt"; run test --stage audit
check "accepted advisories: passed as --ignore and listed" bash -c "[ '$RC' -eq 0 ] && grep -q 'audit --deny warnings --ignore RUSTSEC-2099-0002 --ignore RUSTSEC-2099-0003' '$FAKE/audit.args' && grep -q 'accepted advisories: 2' '$TMP/out'"
world; printf 'RUSTSEC-2020-0001 | old | review-by 2000-01-01\n' >"$C/audit-accepted.txt"; run test --stage audit
check "accepted advisory past its review date: FAIL, cargo audit not run" bash -c "[ '$RC' -eq 1 ] && grep -q 'review date 2000-01-01 has passed' '$TMP/out' && ! test -e '$FAKE/audit.args'"
for bad in "RUSTSEC-1 | r | review-by 2999-01-01" "RUSTSEC-2099-0004 |  | review-by 2999-01-01" "RUSTSEC-2099-0004 | r | someday" "RUSTSEC-2099-0004 | r"; do
  world; printf '%s\n' "$bad" >"$C/audit-accepted.txt"; run test --stage audit
  check "malformed accepted entry '$bad': FAIL, nothing suppressed" bash -c "[ '$RC' -eq 1 ] && grep -q 'expected' '$TMP/out' && ! test -e '$FAKE/audit.args'"
done
world; run test
check "test without --stage includes the audit row" bash -c "grep -qE '^PASS +audit' '$TMP/out'"
run test --stage bogus; check "test: bad stage exit 2" test "$RC" -eq 2

world; touch "$FAKE/installed" "$FAKE/svc_activating"; run stop
check "stop: a sync run in progress (activating) is stopped" bash -c "[ '$RC' -eq 0 ] && grep -q 'service: stopped' '$TMP/out' && ! test -e '$FAKE/svc_activating'"

# server control and package removal
HC="$R/catalog-server/catalog-host.conf"; CTLF="$TMP/pk/catalog-ctl"; INSF="$TMP/pk/catalog-install"
mkdir -p "$TMP/pk"; sed "s|^CTL=.*|CTL=$CTLF|; s|^INSTALLER=.*|INSTALLER=$INSF|" "$SRC/catalog-host.conf" >"$HC"
printf '#!/bin/bash\necho "catalog-ctl $*" >>"$FAKE/calls.log"\necho "ctl $1 $2"\nexit "$(cat "$FAKE/ctl.rc" 2>/dev/null || echo 0)"\n' >"$CTLF"
printf '#!/bin/bash\necho "catalog-install $*" >>"$FAKE/calls.log"\nexit "$(cat "$FAKE/drop.rc" 2>/dev/null || echo 0)"\n' >"$INSF"
printf '#!/bin/bash\necho "local-test-db.sh $*" >>"$FAKE/calls.log"\nexit "$(cat "$FAKE/testdb.rc" 2>/dev/null || echo 0)"\n' >"$R/catalog-server/local-test-db.sh"
chmod +x "$CTLF" "$INSF" "$R/catalog-server/local-test-db.sh"
fake dpkg <<'X'
#!/bin/bash
[ "$1" = --print-architecture ] && { echo amd64; exit 0; }
echo "dpkg $*" >>"$FAKE/calls.log"
if [ -s "$FAKE/lock.count" ]; then n="$(cat "$FAKE/lock.count")"; if [ "$n" -gt 0 ]; then echo $((n - 1)) >"$FAKE/lock.count"; echo "dpkg: error: dpkg frontend lock was locked by another process with pid 1" >&2; exit 2; fi; fi
[ -f "$FAKE/fail_dpkg" ] && exit 1
[ -f "$FAKE/dpkg_noop" ] && exit 0
case "$2" in novarc-catalog-server) rm -f "$FAKE/pkgver.server" ;; *) rm -f "$FAKE/pkgver" ;; esac
X
pkgs() { world; echo 0.1.0 >"$FAKE/pkgver"; echo 0.1.0 >"$FAKE/pkgver.server"; }
order() { grep -E '^(local-test-db|catalog-install|dpkg|catalog-ctl)' "$CALLS" | tr '\n' '|'; }
is() { [ "$1" = "$2" ]; }

for a in start stop restart status logs; do for tg in server https all; do
  world; run "$a" "$tg"
  check "$a $tg: catalog-ctl through sudo, no AWS call, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -qx 'sudo $CTLF $a $tg' '$CALLS' && grep -qx 'catalog-ctl $a $tg' '$CALLS' && ! grep -q '^aws ' '$CALLS'"
done; done
world; echo 1 >"$FAKE/ctl.rc"; run status server; check "status server: exit code of catalog-ctl returned" test "$RC" -eq 1
world; run logs server --lines 5 --follow; check "logs server passes --lines and --follow" has "catalog-ctl logs server --lines 5 --follow" "$CALLS"
world; echo 130 >"$FAKE/ctl.rc"; run logs all --follow; check "logs all --follow ended by Ctrl-C: exit 0" test "$RC" -eq 0
run logs all; check "logs all: exit 130 without --follow is kept" test "$RC" -eq 130
for bad in "logs server --lines 0" "logs server --lines" "logs server --files-only" "start server --interval 30s" "stop all --x"; do
  world; run $bad; check "'$bad': exit 2, catalog-ctl not run" bash -c "[ '$RC' -eq 2 ] && ! grep -q '^catalog-ctl' '$CALLS'"
done
world; chmod -x "$CTLF"; run start server; chmod +x "$CTLF"
check "start server without the package: exit 1, says to install" bash -c "[ '$RC' -eq 1 ] && grep -q 'cat-ctl.sh install' '$TMP/out'"
fake curl <<'X'
#!/bin/bash
echo "curl $*" >>"$FAKE/calls.log"
exit "$(cat "$FAKE/curl.rc" 2>/dev/null || echo 0)"
X
chmod -x "$CTLF"
world; echo 7 >"$FAKE/curl.rc"; run status https
check "status https without the package, connection refused: says nothing answers, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'https: not installed, nothing answers at https://localhost' '$TMP/out' && ! grep -q '^sudo' '$CALLS'"
for c in 0 28 60; do
  world; echo "$c" >"$FAKE/curl.rc"; run status https
  check "status https without the package, curl exit $c: says a program still answers, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'another program still answers at https://localhost' '$TMP/out'"
done
world; run start https
check "start https without the package: exit 1, says to install" bash -c "[ '$RC' -eq 1 ] && grep -q 'cat-ctl.sh install' '$TMP/out'"
chmod +x "$CTLF"
world; run stop sync; check "stop sync is the sync command, not catalog-ctl" bash -c "[ '$RC' -eq 0 ] && grep -q 'nothing to stop' '$TMP/out' && ! grep -q '^catalog-ctl' '$CALLS'"
world; run logs sync --files-only; check "logs sync keeps the options of logs" test "$RC" -eq 0

pkgs; run purge
check "purge: both packages removed, server first, data not touched" is "$RC $(order)" "0 dpkg --purge novarc-catalog-server|dpkg --purge novarc-catalog-sync|"
check "purge prints one removed line per package" bash -c "[ \$(grep -c 'package novarc-catalog-.*: removed' '$TMP/out') -eq 2 ]"
: >"$CALLS"; run purge
check "purge again: already removed twice, dpkg not run" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c 'already removed' '$TMP/out') -eq 2 ] && ! grep -q '^dpkg' '$CALLS'"
pkgs; run purge --database
check "purge --database: test database, drop-data, then the packages" is "$RC $(order)" "0 local-test-db.sh --drop|catalog-install --drop-data --yes|dpkg --purge novarc-catalog-server|dpkg --purge novarc-catalog-sync|"
pkgs; echo 1 >"$FAKE/testdb.rc"; run purge --database
check "purge --database: test database not dropped: stops, packages kept" is "$RC $(order)" "1 local-test-db.sh --drop|"
pkgs; echo 3 >"$FAKE/drop.rc"; run purge --database
check "purge --database: drop-data fails: its exit code, packages kept" is "$RC $(order)" "3 local-test-db.sh --drop|catalog-install --drop-data --yes|"
world; mv "$INSF" "$INSF.off"; run purge --database
check "purge --database without the installer while the data exists: exit 1, says to install" bash -c "[ '$RC' -eq 1 ] && grep -q 'cat-ctl.sh install' '$TMP/out'"
world; rm -f "$ETC/DB.secrets"; run purge --database; mv "$INSF.off" "$INSF"
check "purge --database when all is gone: already removed three times, exit 0" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c 'already removed' '$TMP/out') -eq 3 ]"
sed -i "s|^DPKG_LOCK_WAIT_SECONDS=.*|DPKG_LOCK_WAIT_SECONDS=2|; s|^DPKG_LOCK_POLL_SECONDS=.*|DPKG_LOCK_POLL_SECONDS=1|" "$R/catalog-server/cat-ctl.conf"
pkgs; echo 1 >"$FAKE/lock.count"; run purge
check "purge: package lock held once: waits, then removes both" bash -c "[ '$RC' -eq 0 ] && grep -q 'another package program is running' '$TMP/out' && [ \$(grep -c 'novarc-catalog-.*: removed' '$TMP/out') -eq 2 ]"
pkgs; echo 99 >"$FAKE/lock.count"; run purge
check "purge: package lock never released: exit 1 with dpkg's message" bash -c "[ '$RC' -eq 1 ] && grep -q 'lock was locked' '$TMP/out'"
pkgs; touch "$FAKE/fail_dpkg"; run purge; check "purge: dpkg fails: exit 1" test "$RC" -eq 1
pkgs; touch "$FAKE/dpkg_noop"; run purge; check "purge: package still there after dpkg: exit 1" test "$RC" -eq 1
pkgs; run purge --all; check "purge: unknown option exits 2, nothing removed" is "$RC $(order)" "2 "

check "no script or config reads PREREQUISITES.md" bash -c "! grep -q 'PREREQUISITES.md' '$SRC/cat-ctl.sh' '$SRC/cat-ctl.conf' '$SRC/install-prerequisites.sh' '$SRC/prerequisites.conf'"

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

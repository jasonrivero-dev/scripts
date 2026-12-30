#!/usr/bin/env bash
# Tests catalog-host.sh with a fake ssh and scp on a private PATH. Never contacts a real host.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; export BIN FAKE
R="$TMP/repo"
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
mkdir -p "$R/catalog-server/lib"
cp "$SRC/catalog-host.sh" "$SRC/catalog-host.conf" "$SRC/cat-ctl.conf" "$SRC/api.conf" "$SRC/database.conf" "$SRC/aws-cli-team.pub" "$R/catalog-server/"
cp "$SRC/lib/host-aws.sh" "$SRC/lib/host-install.sh" "$SRC/lib/host-sync-config.sh" "$SRC/lib/host-status.sh" "$SRC/lib/host-service.sh" "$SRC/lib/dpkg-wait.sh" "$SRC/lib/host-web.sh" "$SRC/lib/web-conf.sh" "$SRC/lib/deb-content.sh" "$R/catalog-server/lib/"
mkdir -p "$R/catalog-server/web-test/package" "$R/catalog-server/local/deb"
WEBC="$R/catalog-server/web-test/package/package.conf"; WEBDEBS="$R/catalog-server/local/deb"
cp "$SRC/sync-profiles.awk" "$R/catalog-server/"
S="$R/catalog-server/catalog-host.sh"
C="$R/catalog-server/catalog-host.conf"
sed -i -E 's/^(PROFILE=[^|]*\|[^|]*\|).*/\1/' "$C" # the tests set their own role ARNs, whatever the real file holds
PRISTINE="$TMP/catalog-host.conf.pristine"; cp "$C" "$PRISTINE"
sed -i "s|^SECRETS_FILE=.*|SECRETS_FILE=$TMP/DB.secrets|" "$R/catalog-server/database.conf"
BC="$R/catalog-server/cat-ctl.conf"; AC="$R/catalog-server/api.conf"
cp "$BC" "$TMP/cat-ctl.conf.pristine"; cp "$AC" "$TMP/api.conf.pristine"
H="$TMP/host"; DEBDIR="$TMP/catalog/target/debian"; DEBVER="$TMP/debver"; export H FAKE
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp basename wc tee test true sha256sum md5sum xargs timeout ls find tail chmod cmp; do
  ln -s "$(type -P "$t")" "$BIN/$t"
done
cat >"$BIN/ssh" <<'X'
#!/bin/bash
echo "ssh $*" >>"$FAKE/calls.log"
while [ "${1:-}" = -o ]; do shift 2; done
shift
[ -e "$FAKE/ssh.down" ] && exit 255
if [ -t 0 ]; then bash -c "$*"; else tee "$FAKE/ssh.stdin" | bash -c "$*"; fi
X
cat >"$BIN/sudo" <<'X'
#!/bin/bash
[ -e "$H/nosudo" ] && exit 1
u=""; while [ $# -gt 0 ]; do case "$1" in -n) shift ;; -u) u="$2"; shift 2 ;; *) break ;; esac; done
echo "sudo $*" >>"$FAKE/sudo.log"
[ "$u" != novarc-catalog-server ] || { grep -qxF -- "${*: -1}" "$H/server.reads" 2>/dev/null; exit $?; }
exec "$@"
X
cat >"$BIN/dpkg-query" <<'X'
#!/bin/bash
if [ "$1" = --control-show ]; then cat "$H/ctl.$2.$3" 2>/dev/null; exit; fi
for n; do :; done
if [ -s "$H/pkg.$n" ]; then cat "$H/pkg.$n"; exit 0; fi
[ "$n" = novarc-catalog-sync ] && [ -s "$H/pkg" ] || exit 1
cat "$H/pkg"
X
cat >"$BIN/dpkg" <<'X'
#!/bin/bash
echo "dpkg $*" >>"$FAKE/dpkg.log"
if [ -s "$H/lock.count" ]; then n="$(cat "$H/lock.count")"; if [ "$n" -gt 0 ]; then echo $((n - 1)) >"$H/lock.count"; echo "dpkg: error: dpkg frontend lock was locked by another process with pid 1" >&2; exit 2; fi; fi
[ -e "$H/dpkg.fail" ] && exit 1
if [ "$1" = --purge ]; then
  rm -f "$H/pkg.$2"; rm -f "$H/ctl.$2".*; [ "$2" != novarc-catalog-web-test ] || rm -rf "$H/web-etc" "$H/web.active"; [ "$2" != novarc-catalog-sync ] || rm -f "$H/pkg"; [ "$2" != novarc-catalog-server ] || rm -f "$H/catalog-install"; exit 0
fi
[ "$1" = -i ] || exit 0
shift
for f; do b="$(basename "$f" .deb)"; n="${b%%_*}"; v="$(cut -d_ -f2 <<<"$b")"; echo "$v" >"$H/pkg.$n"; (cd "$FAKE_CONTENT" && [ ! -e "$n" ] || md5sum "$n") >"$H/ctl.$n.md5sums"; [ "$n" != novarc-catalog-sync ] || echo "$v" >"$H/pkg"; done
exit 0
X
cat >"$BIN/install" <<'X'
#!/bin/bash
a=(); while [ $# -gt 0 ]; do case "$1" in -o|-g) shift 2 ;; *) a+=("$1"); shift ;; esac; done
echo "install ${a[*]}" >>"$FAKE/install.log"
exec /usr/bin/install "${a[@]}"
X
cat >"$BIN/catalog-ctl" <<'X'
#!/bin/bash
echo "catalog-ctl $*" >>"$FAKE/ctl.log"
echo "ctl output: $*"
exit "$(cat "$H/ctl.rc" 2>/dev/null || echo 0)"
X
cat >"$BIN/catalog-install" <<'X'
#!/bin/bash
echo "catalog-install $*" >>"$FAKE/installer.log"
echo "config_profiles=$(grep -c "^aws_profile" "$H/catalog-sync.toml" 2>/dev/null)" >>"$FAKE/installer.log"
[ "${1:-}" != --check ] || { echo "already: fake installer check"; exit "$(cat "$H/check.rc" 2>/dev/null || echo 0)"; }
[ "${1:-}" != --drop-data ] || { echo "dropped: data"; exit "$(cat "$H/installer.rc" 2>/dev/null || echo 0)"; }
[ -f "${2:-}" ] || { echo "error: key file missing" >&2; exit 2; }
cp "$2" "$FAKE/installer.key"
echo "created: fake installer ran"
exit "$(cat "$H/installer.rc" 2>/dev/null || echo 0)"
X
cat >"$BIN/dpkg-deb" <<'X'
#!/bin/bash
if [ "$1" = -I ]; then exit 2; fi
if [ "$1" = -x ]; then b="$(basename "$2")"; cp "$FAKE_CONTENT/${b%%_*}" "$3/" 2>/dev/null; exit 0; fi
case "$2" in *catalog-server_*|*web-test_*) b="$(basename "$2" .deb)"; cut -d_ -f2 <<<"$b" ;; *) cat "$DEBVER_FILE" ;; esac
X
cat >"$BIN/systemctl" <<'X'
#!/bin/bash
u="${*: -1}"
if [ "$u" = novarc-catalog-web-test.service ]; then
  [ "$1" = is-active ] || echo "$1" >>"$FAKE/web.log"
  case "$1" in
    is-active) [ -e "$H/web.active" ]; exit $? ;;
    start|restart) [ -e "$H/web.fail" ] || touch "$H/web.active" ;;
    stop) rm -f "$H/web.active" ;;
  esac
  exit 0
fi
case "$*" in
  "show -p MainPID --value novarc-catalog-server.service") cat "$H/server.pid" 2>/dev/null || echo 0; exit 0 ;;
  "show -p ControlGroup --value novarc-catalog-server.service") echo "/../../..$H/cgroup"; exit 0 ;;
esac
case "$1" in
  is-enabled) [ "$(cat "$H/timer.enabled" 2>/dev/null)" = enabled ]; exit $? ;;
  is-active) [ "$(cat "$H/timer.active" 2>/dev/null)" = active ]; exit $? ;;
  start) echo "systemctl $*" >>"$FAKE/systemctl.log"; cp "$H/journal" "$H/journal.run" 2>/dev/null; exit "$(cat "$H/sync.rc" 2>/dev/null || echo 0)" ;;
esac
X
cat >"$BIN/journalctl" <<'X'
#!/bin/bash
case "$*" in *web-test*) echo "journal web $*"; exit 0 ;; esac
cat "$H/journal.run" 2>/dev/null
X
cat >"$BIN/aws" <<'X'
#!/bin/bash
[ "${1:-}" = --version ] && { cat "$H/awsver" 2>/dev/null; exit; }
echo "AWS_CONFIG_FILE=${AWS_CONFIG_FILE:-} $*" >>"$FAKE/aws.log"
[ "$HOME" = "$(dirname "$H")" ] || { echo "aws: [ERROR]: Permission denied: $HOME/.aws" >&2; exit 255; }
b=""; pr=""; while [ $# -gt 0 ]; do [ "$1" = --bucket ] && b="$2"; [ "$1" = --profile ] && pr="$2"; shift; done
[ -z "$pr" ] || ! grep -qx "$pr" "$H/nocreds" 2>/dev/null || { printf '\naws: [ERROR]: AccessDenied for %s\n' "$pr" >&2; exit 254; }
grep -qx "$b" "$H/denied" 2>/dev/null && { echo "aws: [ERROR]: AccessDenied for $b" >&2; exit 254; }
exit 0
X
cat >"$BIN/stat" <<'X'
#!/bin/bash
cat "$H/stat.out" 2>/dev/null || exit 1
X
cat >"$BIN/ps" <<'X'
#!/bin/bash
[ "${*: -1}" = 4242 ] && cat "$H/server.user"
X
for t in python3 pg_isready; do printf '#!/bin/bash\nexit 0\n' >"$BIN/$t"; done
cp "$BIN/aws" "$BIN/aws.keep"
export DEBVER_FILE="$DEBVER"
cat >"$BIN/scp" <<'X'
#!/bin/bash
echo "scp $*" >>"$FAKE/calls.log"
[ -e "$FAKE/scp.fail" ] && exit 1
dst="${*: -1}"; cp "${*: -2:1}" "${dst#*:}"
X
chmod +x "$BIN/catalog-ctl" "$BIN/dpkg" "$BIN/install" "$BIN/catalog-install" "$BIN/ssh" "$BIN/scp" "$BIN/sudo" "$BIN/dpkg-query" "$BIN/dpkg-deb" "$BIN/systemctl" "$BIN/journalctl" "$BIN/aws" "$BIN/stat" "$BIN/ps" "$BIN/python3" "$BIN/pg_isready"

mkdir -p "$TMP/tools"
cat >"$TMP/tools/uname" <<'X'
#!/bin/bash
cat "$H/arch" 2>/dev/null || echo x86_64
X
cat >"$TMP/tools/curl" <<'X'
#!/bin/bash
echo "curl $*" >>"$FAKE/curl.log"
[ -e "$H/curl.fail" ] && exit 22
case "$*" in *169.254.169.254*)
  if [ "$(cat "$H/cgroup/cgroup.procs" 2>/dev/null)" = "$$" ]; then cat "$H/inside.code" 2>/dev/null || { printf 000; exit 7; }; else cat "$H/outside.code" 2>/dev/null || printf 401; fi; exit 0 ;; esac
case "$*" in *http_code*) case "$*" in *https://localhost*) cat "$H/https.code" 2>/dev/null || echo 401 ;; *) cat "$H/page.code" 2>/dev/null || echo 200 ;; esac; exit 0 ;; esac
out=""; url=""; while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
echo "payload of $url" >"$out"
X
cat >"$TMP/tools/gpg" <<'X'
#!/bin/bash
echo "gpg GNUPGHOME=${GNUPGHOME:-} $*" >>"$FAKE/gpg.log"
case "$*" in
  *--import*) [ -e "$H/badkey" ] && exit 2; exit 0 ;;
  *--fingerprint*) echo "pub:-:4096:1:A6310ACC4672475C:::::::scESC::::::23::0:"; echo "fpr:::::::::$(cat "$H/gpg.fpr" 2>/dev/null || echo "$PINNED"):" ;;
  *--verify*) [ -e "$H/badsig" ] && { echo "[GNUPG:] BADSIG X Y"; exit 1; }; echo "[GNUPG:] VALIDSIG SUBKEYFPR 2026-12-23 0 4 0 1 10 00 $PINNED" ;;
esac
X
cat >"$TMP/tools/unzip" <<'X'
#!/bin/bash
echo "unzip $*" >>"$FAKE/unzip.log"
[ -e "$H/unzip.fail" ] && exit 9
d=""; while [ $# -gt 0 ]; do [ "$1" = -d ] && d="$2"; shift; done
mkdir -p "$d/aws"; printf '#!/bin/bash\necho "aws-install" >>"$FAKE/aws-install.log"\n[ -e "$H/install.fail" ] && exit 3\necho "aws-cli/${NEWVER:-2.17.0} Python/3.12 Linux" >"$H/awsver"\n' >"$d/aws/install"; chmod +x "$d/aws/install"
X
cat >"$TMP/tools/apt-get" <<'X'
#!/bin/bash
echo "apt-get $*" >>"$FAKE/apt.log"
[ -e "$H/apt.fail" ] && exit 100
for t in curl gpg unzip; do [ -e "$BIN/$t" ] || cp "$TMP/tools/$t" "$BIN/$t"; done
X
chmod +x "$TMP/tools"/*
PINNED="$(sed -n 's/^AWS_CLI_KEY_FINGERPRINT=//p' "$SRC/catalog-host.conf")"; export TMP PINNED
for t in curl gpg unzip apt-get uname; do cp "$TMP/tools/$t" "$BIN/$t"; done

cat >"$R/catalog-server/api-token.sh" <<'X'
#!/bin/bash
echo "api-token $*" >>"$FAKE/token.log"
f="$STATE/$2-token.jwt"
[ -e "$FAKE/token.fail" ] && exit 1
case "$*" in *--check*) [ -s "$f" ] && [ ! -e "$FAKE/token.ended" ] || exit 1; echo "token: already valid (expires 2026-12-29T12:00:00Z, $f)"; exit 0 ;; esac
if [ -s "$f" ] && [ ! -e "$FAKE/token.ended" ] && [[ "$*" != *--new* ]]; then echo "token: already valid"; exit 0; fi
(umask 077; echo "SECRETTOKEN$RANDOM$RANDOM" >"$f"); rm -f "$FAKE/token.ended"; echo "token: created"
X
chmod +x "$R/catalog-server/api-token.sh"
export STATE="$TMP/state" FAKE_CONTENT="$TMP/content"; mkdir -p "$FAKE_CONTENT"
web_on() { # the dev host also gets the web test app
  sed -i "s#^WEB_TEST_ENVS=.*#WEB_TEST_ENVS=dev#" "$C"
  sed "s#^WEB_ETC_DIR=.*#WEB_ETC_DIR=$H/web-etc#; s#^WEB_STATE_DIR=.*#WEB_STATE_DIR=$H/web-notes#" "$SRC/web-test/package/package.conf" >"$WEBC"
  mkdir -p "$H/web-etc"; touch "$WEBDEBS/novarc-catalog-web-test_1.0.0+aaa_amd64.deb"
}
run() { PATH="$BIN" "$S" "$@" >"$TMP/out" 2>&1 </dev/null; echo $? >"$TMP/rc"; }
rc() { cat "$TMP/rc"; }
wipe() { [ -d "$1" ] && find "$1" -mindepth 1 -delete; return 0; }
drop_debs() { find "$DEBDIR" -name '*.deb' -delete; }
reset() {
  cp "$PRISTINE" "$C"; cp "$TMP/cat-ctl.conf.pristine" "$BC"
  wipe "$H"; wipe "$FAKE"; mkdir -p "$H" "$DEBDIR"; drop_debs; touch "$DEBDIR/novarc-catalog-sync_1.0.0_amd64.deb"; echo 1.0.0 >"$DEBVER"
  sed -i "s#^INSTALLED_CONFIG=.*#INSTALLED_CONFIG=$H/catalog-sync.toml#; s#^PROFILE_FILE=.*#PROFILE_FILE=$H/aws-config#" "$C"
  touch "$DEBDIR/novarc-catalog-server_1.0.0-1_amd64.deb"; mkdir -p "$TMP/state"; cp "$TMP/api.conf.pristine" "$AC"
  printf -- '-----BEGIN PUBLIC KEY-----\nTESTKEYTEXT\n-----END PUBLIC KEY-----\n' >"$TMP/state/jwt-public.pem"
  sed -i "s#^STATE_DIR=.*#STATE_DIR=$TMP/state#" "$AC"
  sed -i "s#^INSTALLER=.*#INSTALLER=$H/catalog-install#; s#^CTL=.*#CTL=$BIN/catalog-ctl#" "$C"; cp "$BIN/catalog-install" "$H/catalog-install"
  sed -i "s#^CATALOG_REPO=.*#CATALOG_REPO=$TMP/catalog#" "$BC"
  cp "$BIN/aws.keep" "$BIN/aws"; chmod +x "$BIN/aws"
  cp "$SRC/web-test/package/package.conf" "$WEBC"; sed -i "s#^WEB_TEST_ENVS=.*#WEB_TEST_ENVS=none#; /^ROBOT_DATA=/d; /^RELEASE_NOTES=/d" "$C"
  wipe "$WEBDEBS"; wipe "$FAKE_CONTENT"; rm -f "$TMP/state/"*-token.jwt; cp "$TMP/tools/curl" "$BIN/curl"
}
BUCKET_KEYS="swr-test novai-test novai-prod cat-prod"
PROFILES="$(grep -c '^PROFILE=dev|' "$HERE/../catalog-host.conf")"
host_installed() { # a host with everything in place and a healthy sync
  local k
  echo 1.0.0 >"$H/pkg"; touch "$H/aws-config"; echo enabled >"$H/timer.enabled"; echo active >"$H/timer.active"
  echo "640 root:novarc" >"$H/stat.out"
  echo 4242 >"$H/server.pid"; echo novarc-catalog-server >"$H/server.user"; mkdir -p "$H/cgroup"
  printf '[[sources]]\nbucket = "novarc-repo-x"\naws_profile = "ota3-dev"\n' >"$H/catalog-sync.toml"
  : >"$H/journal"
  for k in $BUCKET_KEYS; do
    printf '\n[robot_data.%s]\nbucket = "novarc-data-us-west-2-%s"\naws_profile = "%s"\n' "$k" "$k" "$k" >>"$H/catalog-sync.toml"
    echo "robot data '$k': 3 robot(s) listed, 0 without a report, 3 read, 3 stored, 0 unchanged, 0 skipped, 0 failed, 0 entries skipped" >>"$H/journal"
  done
}
host_tree() { find "$H" -type f -printf '%p %s\n' | sort; }
set_host() { sed -i "s#^HOST=$1|.*#HOST=$1|$2|$3|$4|$5#" "$C"; }
fill_arns() { sed -i -E "s#^(PROFILE=$1\|[a-z0-9-]+)\|\$#\1|arn:aws:iam::000000000000:role/test#" "$C"; }
no_calls() { [ ! -s "$FAKE/calls.log" ]; }
rc_is() { [ "$(rc)" = "$1" ]; }
dev_ready() { set_host dev dev-host ssh ec2-user us-west-2; }

check "bash -n catalog-host.sh" bash -n "$SRC/catalog-host.sh"
check "bash -n catalog-host.test.sh" bash -n "$HERE/catalog-host.test.sh"

reset; run --help
check "--help exits 0" rc_is 0
check "--help lists the four commands" bash -c "grep -q check '$TMP/out' && grep -q install '$TMP/out' && grep -q config '$TMP/out' && grep -q status '$TMP/out'"
check "--help names the conf file" has "catalog-host.conf" "$TMP/out"
check "--help prints an example" has "Example:" "$TMP/out"
run -h
check "-h exits 0 and prints Usage" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q Usage '$TMP/out'"

run
check "no command exits 2" rc_is 2
run frobnicate
check "unknown command exits 2" rc_is 2
run --frobnicate check
check "unknown option exits 2" rc_is 2
run check status
check "two commands exit 2" rc_is 2
run --env
check "--env without a name exits 2" rc_is 2

reset; set_host dev "" ssh ubuntu us-west-2; run check
check "empty alias exits 1" rc_is 1
check "empty alias message names HOST dev" has "check: HOST dev has no ssh alias in catalog-host.conf" "$TMP/out"
check "empty alias makes no remote call" no_calls

reset; set_host dev dev-host "" ec2-user us-west-2; run check
check "empty transport message names HOST dev" has "check: HOST dev has no transport in catalog-host.conf" "$TMP/out"
reset; set_host dev dev-host ssm ec2-user us-west-2; run check
check "unknown transport message" has "check: transport ssm is not built" "$TMP/out"
check "unknown transport makes no remote call" no_calls
reset; set_host dev dev-host ssh "" us-west-2; run check
check "empty ssh user message" has "check: HOST dev has no ssh user in catalog-host.conf" "$TMP/out"
reset; set_host dev dev-host ssh ec2-user ""; run check
check "empty region message" has "check: HOST dev has no AWS region in catalog-host.conf" "$TMP/out"

reset; dev_ready; run config
check "empty ARN exits 1" rc_is 1
check "empty ARN message names the entry" has "config: PROFILE dev/ota3-dev has no role ARN in catalog-host.conf" "$TMP/out"
check "empty ARN makes no remote call" no_calls
check "empty ARN message is one error line" bash -c "[ \"\$(grep -c error '$TMP/out')\" = 1 ]"
run check
check "check does not need ARNs" has "ssh " "$FAKE/calls.log"
reset; dev_ready; fill_arns dev; run config
check "config passes validation with every ARN set" bash -c "! grep -q 'has no role ARN' '$TMP/out'"

reset; run --env nope check
check "unknown env exits 2" rc_is 2
check "unknown env message" has "unknown env nope" "$TMP/out"

reset; fill_arns dev; fill_arns prod; set_host prod prod-host ssh ec2-user us-west-2; run --env prod config
check "--env prod uses the prod host row" has "ec2-user@prod-host" "$FAKE/calls.log"
set_host dev "" ssh ubuntu us-west-2; run check
check "default env stays dev" has "check: HOST dev has no ssh alias" "$TMP/out"
reset; dev_ready; fill_arns dev; set_host prod prod-host ssh ec2-user us-west-2; run --env prod config
check "--env prod config names a prod profile" has "config: PROFILE prod/ota3-dev has no role ARN" "$TMP/out"
reset; set_host prod prod-host ssh ec2-user us-west-2; fill_arns prod; run --env prod config
check "--env prod passes with the prod rows set" has "ec2-user@prod-host" "$FAKE/calls.log"
sed -i 's#^DEFAULT_ENV=.*#DEFAULT_ENV=prod#' "$C"; run config
check "DEFAULT_ENV selects the host" has "ec2-user@prod-host" "$FAKE/calls.log"

reset; echo "BOGUS_KEY=1" >>"$C"; run check
check "unknown conf key exits 1" has "unknown key BOGUS_KEY" "$TMP/out"
reset; echo "HOST=x|y" >>"$C"; run check
check "malformed HOST row exits 1" has "HOST row needs 5 fields" "$TMP/out"
reset; echo "PROFILE=dev|" >>"$C"; run check
check "malformed PROFILE row exits 1" has "PROFILE row needs 3 fields" "$TMP/out"
reset; sed -i 's#^SYNC_WAIT_SECONDS=.*#SYNC_WAIT_SECONDS=abc#' "$C"; run check
check "non-numeric setting exits 1" has "SYNC_WAIT_SECONDS must be a whole number" "$TMP/out"
reset; sed -i '/^REMOTE_TMP_PREFIX=/d' "$C"; run check
check "missing setting exits 1" has "REMOTE_TMP_PREFIX is missing" "$TMP/out"

transport_test() { ( set +e; source "$S"; load_conf; ENV_NAME=dev; H_USER=ec2-user; H_ALIAS=dev-host; PATH="$BIN"; "$@" ) </dev/null; }
reset
transport_test host_transport run echo hi >/dev/null 2>&1
check "run calls ssh with user@alias and the command" has "ec2-user@dev-host echo hi" "$FAKE/calls.log"
check "run passes the batch option" has "-o BatchMode=yes" "$FAKE/calls.log"
check "run passes the connect timeout" has "-o ConnectTimeout=15" "$FAKE/calls.log"
echo payload | ( set +e; source "$S"; load_conf; H_USER=ec2-user; H_ALIAS=dev-host; PATH="$BIN"; host_transport run cat ) >/dev/null 2>&1
check "run passes standard input through" has "payload" "$FAKE/ssh.stdin"
transport_test host_transport put /tmp/a.deb /tmp/x/a.deb >/dev/null 2>&1
check "put calls scp with the target" has "ec2-user@dev-host:/tmp/x/a.deb" "$FAKE/calls.log"
transport_test host_transport frob >/dev/null 2>&1; trc=$?
check "unknown mode exit code is 2" [ "$trc" = 2 ]


# check
reset; dev_ready; rm -f "$H/catalog-install"; run check
check "check on an empty host exits 1" rc_is 1
check "empty host: installer missing" has "missing installer" "$TMP/out"
check "empty host: profile file missing" has "missing profile file" "$TMP/out"
check "empty host: sudo, aws and both local package files are ok" bash -c "grep -q 'ok passwordless sudo for ec2-user' '$TMP/out' && grep -q 'ok prerequisite aws' '$TMP/out' && grep -q 'ok local package file novarc-catalog-sync' '$TMP/out' && grep -q 'ok local package file novarc-catalog-server' '$TMP/out'"
check "check no longer looks at the package, database, env file or timer" bash -c "! grep -qE 'package novarc|database|env file|timer|psql' '$TMP/out'"
reset; dev_ready; before="$(host_tree)"; run check
check "check changes nothing on the host" [ "$before" = "$(host_tree)" ]
check "check runs no sync" [ ! -e "$FAKE/systemctl.log" ]
reset; dev_ready; host_installed; run check
check "check on an installed host exits 0" rc_is 0
check "installed host: nothing missing" hasnt "missing" "$TMP/out"
check "check runs the installer with --check and shows its lines" bash -c "grep -qF 'catalog-install --check' '$FAKE/installer.log' && grep -qF 'already: fake installer check' '$TMP/out'"
reset; dev_ready; host_installed; echo 1 >"$H/check.rc"; run check
check "a failing installer check makes check exit 1" rc_is 1
reset; dev_ready; host_installed; touch "$H/nosudo"; run check
check "no passwordless sudo is reported" has "missing passwordless sudo for ec2-user" "$TMP/out"
reset; dev_ready; host_installed; rm -f "$BIN/aws"; run check
check "a missing aws CLI is reported" has "missing prerequisite aws" "$TMP/out"
reset; dev_ready; host_installed; drop_debs; run check
check "a missing local package file is reported with the build command" bash -c "grep -qF 'missing local package file novarc-catalog-sync (build it with: ./cat-ctl.sh build --deb)' '$TMP/out' && grep -qF 'missing local package file novarc-catalog-server' '$TMP/out' && [ \"\$(cat '$TMP/rc')\" = 1 ]"
reset; dev_ready; touch "$FAKE/ssh.down"; run check
check "an unreachable host exits 1 with a message" has "check: cannot reach dev-host over ssh as ec2-user" "$TMP/out"

# status
reset; dev_ready; host_installed; run status
check "status on a healthy host exits 0" rc_is 0
check "status: package equals the local .deb" has "ok package novarc-catalog-sync 1.0.0 equals the local .deb" "$TMP/out"
check "status: config mode and owner" has "ok config $H/catalog-sync.toml is 640 root:novarc" "$TMP/out"
check "status: one readable line per bucket" bash -c "[ \"\$(grep -c 'readable with profile' '$TMP/out')\" = 4 ]"
check "status: the server has its own account, reads no secrets and gets no AWS credentials" bash -c "grep -qF 'ok novarc-catalog-server.service runs as novarc-catalog-server' '$TMP/out' && [ \"\$(grep -c 'ok novarc-catalog-server cannot read ' '$TMP/out')\" = 2 ] && grep -qF 'ok novarc-catalog-server.service cannot reach the AWS credentials of the host' '$TMP/out'"
check "status: timer enabled and active" has "ok timer novarc-catalog-sync.timer enabled and active" "$TMP/out"
check "status: sync exit 0" has "ok sync run exited 0" "$TMP/out"
check "status: one robot data line per bucket" bash -c "[ \"\$(grep -c 'reported, 0 failed' '$TMP/out')\" = 4 ]"
check "status runs exactly one sync" bash -c "[ \"\$(grep -c start '$FAKE/systemctl.log')\" = 1 ]"
check "bucket probe uses the profile file, profile and region" has "AWS_CONFIG_FILE=$H/aws-config s3api list-objects-v2 --bucket novarc-data-us-west-2-swr-test --max-items 1 --profile swr-test --region us-west-2" "$FAKE/aws.log"
check "bucket probe runs as the service user" has "sudo env HOME=$(dirname "$H") AWS_CONFIG_FILE=$H/aws-config aws" "$FAKE/sudo.log"
reset; dev_ready; host_installed; echo novarc-data-us-west-2-swr-test >"$H/denied"; run status
check "a denied bucket exits 1" rc_is 1
check "a denied bucket is named" has "fail bucket swr-test (novarc-data-us-west-2-swr-test) not readable with profile swr-test: aws: [ERROR]: AccessDenied for novarc-data-us-west-2-swr-test" "$TMP/out"
reset; dev_ready; host_installed; echo 1 >"$H/sync.rc"; run status
check "a failed sync exits 1" rc_is 1
check "a failed sync reports its exit code" has "fail sync run exited 1; its last log lines:" "$TMP/out"
check "a failed sync shows its log lines" bash -c "grep -q \"^    .*robot data\" '$TMP/out'"
reset; dev_ready; host_installed; sed -i "/'novai-test'/d" "$H/journal"; run status
check "a bucket with no robot data line fails" has "fail sync run has no robot data line for novai-test" "$TMP/out"
reset; dev_ready; host_installed; sed -i "s/0 failed/2 failed/" "$H/journal"; run status
check "a robot data line with failures fails" has "fail robot data 'cat-prod': 2 failed" "$TMP/out"
with_notes() { printf '\n[[release_notes]]\nkey = "unstable"\ntable = "t"\naws_profile = "p"\n' >>"$H/catalog-sync.toml"; }
NOTES_LINE="release notes 'unstable': 12 entries read, 0 stored, 10 unchanged, 0 removed, 2 unmatched, 0 skipped"
reset; dev_ready; host_installed; with_notes; echo "INFO $NOTES_LINE" >>"$H/journal"; run status
check "status: the release notes line of the sync is shown, four buckets as before" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF \"ok $NOTES_LINE\" '$TMP/out' && [ \"\$(grep -c 'readable with profile' '$TMP/out')\" = 4 ]"
reset; dev_ready; host_installed; with_notes; echo "WARN not read: table 't' (profile 'p')" >>"$H/journal"; echo "catalog-sync finished: checked=1, changed=0, rows_upserted=0, not read=1" >>"$H/journal"; run status
check "status: a table that was not read fails with its name, although the sync exits 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF \"fail sync run: not read: table 't' (profile 'p')\" '$TMP/out' && grep -qF 'fail sync run has no release notes line for unstable' '$TMP/out' && [ \"\$(grep -c 'fail sync run: ' '$TMP/out')\" = 1 ]"
reset; dev_ready; host_installed; drop_debs; run status
check "no local .deb warns and does not fail" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'no local .deb to compare' '$TMP/out'"
reset; dev_ready; host_installed; echo 0.9.0 >"$H/pkg"; run status
check "a version different from the local .deb fails" has "fail package novarc-catalog-sync 0.9.0, local .deb 1.0.0" "$TMP/out"
reset; dev_ready; host_installed; echo "644 root:root" >"$H/stat.out"; run status
check "a wrong config mode fails" has "fail config $H/catalog-sync.toml is '644 root:root', expected 640 root:novarc" "$TMP/out"
reset; dev_ready; host_installed; echo novarc >"$H/server.user"; run status
check "a server under the account of the sync fails" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF \"fail novarc-catalog-server.service runs as 'novarc', expected novarc-catalog-server\" '$TMP/out'"
reset; dev_ready; host_installed; rm -f "$H/server.pid"; run status
check "a stopped server fails" has "fail novarc-catalog-server.service runs as 'nothing'" "$TMP/out"
reset; dev_ready; host_installed; echo "$TMP/DB.secrets" >"$H/server.reads"; run status
check "a server that reads the database password fails" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'fail novarc-catalog-server can read $TMP/DB.secrets' '$TMP/out'"
reset; dev_ready; host_installed; printf 401 >"$H/inside.code"; run status
check "a server that reaches the AWS credentials fails" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF \"fail AWS credentials of the host: the server gets '401' (expected 000)\" '$TMP/out'"
reset; dev_ready; host_installed; printf 000 >"$H/outside.code"; run status
check "no answer on the host itself proves nothing: fails" has "the host itself '000' (expected an answer)" "$TMP/out"
reset; dev_ready; host_installed; echo inactive >"$H/timer.active"; run status
check "an inactive timer fails" has "fail timer novarc-catalog-sync.timer is not enabled and active" "$TMP/out"
reset; dev_ready; host_installed; : >"$H/catalog-sync.toml"; run status
check "a config with no robot_data tables fails" has "fail no [robot_data.*] tables in $H/catalog-sync.toml" "$TMP/out"
reset; dev_ready; touch "$FAKE/ssh.down"; run status
check "status on an unreachable host exits 1" has "status: cannot reach dev-host over ssh as ec2-user" "$TMP/out"

# step 0: the AWS CLI install
aws_host() { reset; dev_ready; for t in curl gpg unzip; do cp "$TMP/tools/$t" "$BIN/$t"; done; }
aws_host; echo "aws-cli/2.15.0 Python/3.11 Linux" >"$H/awsver"; run aws-cli
check "aws-cli at the minimum version: already installed, nothing downloaded" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'aws-cli: already installed 2.15.0' '$TMP/out' && [ ! -e '$FAKE/curl.log' ] && [ ! -e '$FAKE/apt.log' ]"
aws_host; run aws-cli
check "aws-cli on a bare host: exit 0, installed, version printed" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'aws-cli: installed 2.17.0 (created)' '$TMP/out'"
check "aws-cli downloads the zip and the .sig for the host architecture" bash -c "grep -qF 'awscli-exe-linux-x86_64.zip.sig' '$FAKE/curl.log' && grep -c 'awscli-exe-linux-x86_64.zip' '$FAKE/curl.log' | grep -q 2 && grep -qF -- '--max-time 300' '$FAKE/curl.log'"
check "aws-cli verifies the signature and runs the installer through sudo" bash -c "grep -qF 'signature of awscli-exe-linux-x86_64.zip verified' '$TMP/out' && grep -q 'aws/install' '$FAKE/sudo.log'"
check "aws-cli uploads the key file with scp and leaves no work directory" bash -c "grep -q '^scp .*aws-cli-team.pub' '$FAKE/calls.log' && ! ls /tmp | grep -q '^catalog-host\\.'"
run aws-cli
check "aws-cli again: already installed, no second download" bash -c "grep -qF 'aws-cli: already installed 2.17.0' '$TMP/out' && [ \$(wc -l <'$FAKE/curl.log') -eq 2 ]"
aws_host; echo aarch64 >"$H/arch"; run aws-cli
check "aws-cli on an arm host downloads the aarch64 zip" has "awscli-exe-linux-aarch64.zip" "$FAKE/curl.log"
aws_host; echo "aws-cli/2.1.0 Python/3.8 Linux" >"$H/awsver"; run aws-cli
check "aws-cli below the minimum is upgraded" has "aws-cli: installed 2.17.0 (created)" "$TMP/out"
aws_host; rm -f "$BIN/unzip"; run aws-cli
check "aws-cli installs a missing tool package with apt-get through sudo" bash -c "grep -qF 'apt-get install -y -q unzip' '$FAKE/apt.log' && grep -qF 'tools: installed unzip (created)' '$TMP/out' && grep -qF 'aws-cli: installed 2.17.0' '$TMP/out'"
aws_host; : >"$H/apt.fail"; rm -f "$BIN/gpg"; run aws-cli
check "aws-cli: a failed apt-get exits 1 and downloads nothing" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'apt-get install failed for gnupg' '$TMP/out' && [ ! -e '$FAKE/curl.log' ]"
aws_host; echo AAAA0000AAAA0000AAAA0000AAAA00000000AAAA >"$H/gpg.fpr"; run aws-cli
check "aws-cli: a key with another fingerprint exits 1 before any install" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'key fingerprint is' '$TMP/out' && [ ! -e '$FAKE/aws-install.log' ]"
aws_host; : >"$H/badsig"; run aws-cli
check "aws-cli: a bad signature exits 1 before any install" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'does not verify with the pinned key' '$TMP/out' && [ ! -e '$FAKE/unzip.log' ] && [ ! -e '$FAKE/aws-install.log' ]"
aws_host; : >"$H/badkey"; run aws-cli
check "aws-cli: a key that does not import exits 1" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'key import failed' '$TMP/out'"
aws_host; : >"$H/curl.fail"; run aws-cli
check "aws-cli: a failed download exits 1 and names the URL" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'download of https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip failed' '$TMP/out'"
aws_host; : >"$H/install.fail"; run aws-cli
check "aws-cli: a failing vendor installer exits 1" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'the vendor installer failed' '$TMP/out'"
aws_host; NEWVER=2.10.0 run aws-cli
check "aws-cli: an installed version under the minimum exits 1" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF \"version after the install is '2.10.0'\" '$TMP/out'"
aws_host; touch "$FAKE/ssh.down"; run aws-cli
check "aws-cli on an unreachable host exits 1" has "aws-cli: cannot reach dev-host over ssh as ec2-user" "$TMP/out"
check "the pinned fingerprint in the conf equals the one inside the key file" bash -c "GNUPGHOME=\$(mktemp -d) && chmod 700 \$GNUPGHOME && export GNUPGHOME && [ \"\$(gpg --show-keys --with-colons '$SRC/aws-cli-team.pub' 2>/dev/null | awk -F: '\$1 == \"fpr\" { print \$10; exit }')\" = '$PINNED' ]"

# install: both packages, the token public key, the profile file, the packaged installer
SYNC_TABLES='[[sources]]
key = "unstable-packages"
bucket = "novarc-repo-unstable-dev"

[[sources]]
key = "staging-packages"
bucket = "novarc-repo-stable-prod"

[[sources]]
key = "prod-packages"
bucket = "novarc-repo-stable-prod"

[artifacts.dev]
bucket = "novarc-artifacts-ota3-dev"

[artifacts.prod]
bucket = "novarc-artifacts-ota3-prod"'
repo_cfg() { # the repository config: every table names its profile
  local k
  mkdir -p "$TMP/catalog/config"
  { printf '%s\n' "$SYNC_TABLES" | awk '/^key = "unstable/ { p = "ota3-dev" } /^key = "(staging|prod)/ { p = "ota3-prod" } /^\[artifacts.dev\]/ { p = "ota3-dev" } /^\[artifacts.prod\]/ { p = "ota3-prod" } { print } /^bucket/ { print "aws_profile = \"" p "\"" }'
    for k in $BUCKET_KEYS; do printf '\n[robot_data.%s]\nbucket = "novarc-data-us-west-2-%s"\naws_profile = "%s"\n' "$k" "$k" "$k"; done; } >"$TMP/catalog/config/catalog-sync.toml"
}
packaged_cfg() { # what the package installs on the host: the same tables without aws_profile lines
  local k
  { printf '%s\n' "$SYNC_TABLES"; for k in $BUCKET_KEYS; do printf '\n[robot_data.%s]\nbucket = "novarc-data-us-west-2-%s"\n' "$k" "$k"; done; } >"$H/catalog-sync.toml"
}
inst_host() { reset; dev_ready; fill_arns dev; repo_cfg; packaged_cfg; }
inst_host; run install
check "install on a bare host: exit 0" rc_is 0
check "install: both packages installed with one dpkg -i" bash -c "grep -c '^dpkg -i' '$FAKE/dpkg.log' | grep -q 1 && grep -q 'novarc-catalog-sync_1.0.0_amd64.deb' '$FAKE/dpkg.log' && grep -q 'novarc-catalog-server_1.0.0-1_amd64.deb' '$FAKE/dpkg.log'"
check "install: package lines say installed (created)" bash -c "grep -qF 'package novarc-catalog-sync: installed 1.0.0 (created)' '$TMP/out' && grep -qF 'package novarc-catalog-server: installed 1.0.0-1 (created)' '$TMP/out'"
check "install: the profile file holds every profile, mode 600" bash -c "[ \$(grep -c '^\[profile ' '$H/aws-config') -eq $PROFILES ] && grep -q 'role_arn = arn:aws:iam::000000000000:role/test' '$H/aws-config' && grep -q 'credential_source = Ec2InstanceMetadata' '$H/aws-config' && grep -q 'region = us-west-2' '$H/aws-config' && [ \$(stat -c %a '$H/aws-config') = 600 ]"
check "install: the installer ran with the uploaded key and got the key text" bash -c "grep -q 'catalog-install --token-public-key .*token.pub' '$FAKE/installer.log' && grep -q TESTKEYTEXT '$FAKE/installer.key'"
check "install: the installer output is shown" has "created: fake installer ran" "$TMP/out"
check "install: no work directory is left on the host" bash -c "! ls /tmp | grep -q '^catalog-host\\.'"
check "install: the profile file is written before the installer runs" bash -c "[ \$(grep -n 'install .*aws-config' '$FAKE/install.log' | head -1 | cut -d: -f1) -ge 1 ] && [ -s '$FAKE/installer.log' ]"
run install
check "install again: packages and profile file already, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'package novarc-catalog-sync: already installed 1.0.0' '$TMP/out' && grep -qF 'package novarc-catalog-server: already installed 1.0.0-1' '$TMP/out' && grep -qF 'profile file: already' '$TMP/out' && [ \$(grep -c '^dpkg -i' '$FAKE/dpkg.log') -eq 1 ]"
touch "$DEBDIR/novarc-catalog-server_1.0.1-1_amd64.deb"; run install
check "install: a newer server package is installed alone" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'package novarc-catalog-server: installed 1.0.1-1 (created)' '$TMP/out' && grep -qF 'package novarc-catalog-sync: already installed' '$TMP/out'"
sed -i 's#^PROFILE=dev|ota3-dev|.*#PROFILE=dev|ota3-dev|arn:aws:iam::000000000000:role/changed#' "$C"; run install
check "install: a changed ARN rewrites the profile file and keeps a backup" bash -c "grep -q 'role/changed' '$H/aws-config' && ls '$H' | grep -q '^aws-config.bak-' && grep -qF 'profile file: created' '$TMP/out'"
inst_host; echo 11 >"$H/installer.rc"; run install
check "install: installer exit 11 is the exit code" rc_is 11
inst_host; echo 2 >"$H/installer.rc"; run install
check "install: installer exit 2 is the exit code" rc_is 2
inst_host; : >"$H/dpkg.fail"; run install
check "install: a failed dpkg -i exits 1 and the installer does not run" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'dpkg -i failed' '$TMP/out' && [ ! -e '$FAKE/installer.log' ]"
inst_host; : >"$FAKE/scp.fail"; run install
check "install: a failed upload exits 1, nothing installed" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && [ ! -e '$FAKE/dpkg.log' ] && [ ! -e '$FAKE/installer.log' ] && ! ls /tmp | grep -q '^catalog-host\\.'"
inst_host; printf -- '-----BEGIN RSA PRIVATE KEY-----\nSECRETKEYTEXT\n' >"$TMP/state/jwt-public.pem"; run install
check "install: a private key is refused before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'holds a private key' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; rm -f "$TMP/state/jwt-public.pem"; run install
check "install: a missing public key exits 1 before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'is missing or empty' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; rm -f "$DEBDIR"/novarc-catalog-server_*.deb; run install
check "install: a missing server package exits 1 and names the build command" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'no novarc-catalog-server package' '$TMP/out' && grep -qF 'build --deb' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
reset; dev_ready; run install
check "install with an empty ARN stops before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'has no role ARN' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; touch "$FAKE/ssh.down"; run install
check "install on an unreachable host exits 1" has "install: cannot reach dev-host over ssh as ec2-user" "$TMP/out"
inst_host; run install
check "install: no ARN, key text or password marker in any ssh, scp or sudo argument" bash -c "! grep -q 'role/test\|TESTKEYTEXT' '$FAKE/calls.log' '$FAKE/sudo.log' && ! grep -q 'role/test\|TESTKEYTEXT' '$TMP/out'"
check "install: no repository script is uploaded" bash -c "! grep '^scp ' '$FAKE/calls.log' | grep -qE '\\.sh( |\$)'"
check "install --help lists the install exit code 11" bash -c "PATH='$BIN' '$S' --help | grep -q 'exit code is the installer'"
# install: the aws_profile lines of the repository config are added to the config on the host
inst_host; run install
check "sync config: the first install adds 9 aws_profile lines and says so" bash -c "[ \$(grep -c '^aws_profile' '$H/catalog-sync.toml') -eq 9 ] && grep -qF 'sync config: 9 aws_profile line(s) added to $H/catalog-sync.toml (created; backup' '$TMP/out'"
check "sync config: each table gets the profile of the repository config" bash -c "awk -f '$SRC/sync-profiles.awk' -v mode=map '$H/catalog-sync.toml' | diff - <(awk -f '$SRC/sync-profiles.awk' -v mode=map '$TMP/catalog/config/catalog-sync.toml')"
check "sync config: every other line is unchanged" bash -c "diff <(grep -v '^aws_profile' '$H/catalog-sync.toml') <(cat '$H/catalog-sync.toml.bak-'* )"
check "sync config: a backup of the packaged file is kept" bash -c "[ \$(ls '$H' | grep -c '^catalog-sync.toml.bak-') -eq 1 ]"
check "sync config: written with mode 640" bash -c "grep -q 'install -m 640 .*sync-config.toml $H/catalog-sync.toml' '$FAKE/install.log'"
check "sync config: the installer found the lines already in place" has "config_profiles=9" "$FAKE/installer.log"
check "sync config: the profile lines come after the packages and before the installer" bash -c "[ \$(grep -n 'package novarc-catalog-sync: installed' '$TMP/out' | cut -d: -f1) -lt \$(grep -n 'sync config:' '$TMP/out' | cut -d: -f1) ] && [ \$(grep -n 'sync config:' '$TMP/out' | cut -d: -f1) -lt \$(grep -n 'created: fake installer ran' '$TMP/out' | cut -d: -f1) ]"
run install
check "sync config: the second install says already and adds no backup" bash -c "grep -qF 'sync config: already has the aws_profile lines $H/catalog-sync.toml' '$TMP/out' && [ \$(ls '$H' | grep -c '^catalog-sync.toml.bak-') -eq 1 ] && [ \$(grep -c '^aws_profile' '$H/catalog-sync.toml') -eq 9 ]"
robot_rows() { printf 'ROBOT_DATA=dev|swr-dev|acme-data-dev|swr-test\nROBOT_DATA=prod|prod-only|acme-data-prod|swr-test\n' >>"$C"; }
inst_host; robot_rows; run install
check "robot buckets: the row of the env is added with its profile, the row of another env is not" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -A2 '^\[robot_data.swr-dev\]' '$H/catalog-sync.toml' | tr '\n' ' ' | grep -qF '[robot_data.swr-dev] bucket = \"acme-data-dev\" aws_profile = \"swr-test\"' && ! grep -q prod-only '$H/catalog-sync.toml' && grep -qF 'sync config: 1 robot data bucket(s) added' '$TMP/out' && grep -qF 'sync config: 9 aws_profile line(s) added' '$TMP/out'"
check "robot buckets: one backup for both changes" bash -c "[ \$(ls '$H' | grep -c '^catalog-sync.toml.bak-') -eq 1 ]"
run install
check "robot buckets: the second install says already and writes nothing" bash -c "grep -qF 'sync config: already has the robot data buckets of dev' '$TMP/out' && [ \$(grep -c '^\[robot_data.swr-dev\]' '$H/catalog-sync.toml') -eq 1 ] && [ \$(ls '$H' | grep -c '^catalog-sync.toml.bak-') -eq 1 ]"
inst_host; run install; rm -f "$H"/catalog-sync.toml.bak-*; robot_rows; run install
check "robot buckets: added to a host that is already installed" bash -c "grep -qF 'sync config: 1 robot data bucket(s) added' '$TMP/out' && grep -qF 'sync config: already has the aws_profile lines' '$TMP/out' && [ \$(grep -c '^aws_profile' '$H/catalog-sync.toml') -eq 10 ]"
inst_host; printf 'ROBOT_DATA=dev|again|novarc-data-us-west-2-swr-test|swr-test\n' >>"$C"; run install
check "robot buckets: a bucket that has a table under another key is not added twice" bash -c "! grep -q 'robot_data.again' '$H/catalog-sync.toml' && grep -qF 'already has the robot data buckets' '$TMP/out'"
inst_host; printf 'ROBOT_DATA=dev|swr-dev|acme-data-dev|mystery\n' >>"$C"; run install
check "robot buckets: a profile that is no PROFILE row stops before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'profile mystery of ROBOT_DATA swr-dev is not a PROFILE row of dev' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
notes_row() { printf 'RELEASE_NOTES=dev|unstable|acme-notes|swr-test\nRELEASE_NOTES=prod|prod-notes|acme-prod|swr-test\n' >>"$C"; }
inst_host; notes_row; run install
check "notes tables: the row of the env is added with its profile, the row of another env is not" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -A3 '^\[\[release_notes\]\]' '$H/catalog-sync.toml' | tr '\n' ' ' | grep -qF '[[release_notes]] key = \"unstable\" table = \"acme-notes\" aws_profile = \"swr-test\"' && ! grep -q acme-prod '$H/catalog-sync.toml' && grep -qF 'sync config: 1 release notes table(s) added' '$TMP/out' && [ \$(ls '$H' | grep -c '^catalog-sync.toml.bak-') -eq 1 ]"
check "notes tables: the config is valid TOML with one notes table" python3 -c "import sys,tomllib; t=tomllib.load(open(sys.argv[1],'rb'))['release_notes']; assert len(t)==1" "$H/catalog-sync.toml"
run install
check "notes tables: the second install says already and writes nothing" bash -c "grep -qF 'sync config: already has the release notes tables of dev' '$TMP/out' && [ \$(grep -c '^\[\[release_notes\]\]' '$H/catalog-sync.toml') -eq 1 ] && [ \$(ls '$H' | grep -c '^catalog-sync.toml.bak-') -eq 1 ]"
inst_host; printf 'RELEASE_NOTES=dev|unstable|acme-notes|mystery\n' >>"$C"; run install
check "notes tables: a profile that is no PROFILE row stops before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'profile mystery of RELEASE_NOTES unstable is not a PROFILE row of dev' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; printf '\n[[release_notes]]\nkey = "unstable"\ntable = "acme-notes"\naws_profile = "laptop-only"\n' >>"$TMP/catalog/config/catalog-sync.toml"; run install
check "notes tables: one in the repository config is not taken to the host without a row" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && ! grep -q release_notes '$H/catalog-sync.toml'"
inst_host; sed -i '/^\[artifacts.dev\]/,/^$/ s/^bucket = .*/&\naws_profile = "other"/' "$H/catalog-sync.toml"; run install
check "sync config: a profile that differs is left as it is, with a warning" bash -c "grep -qF 'artifacts:dev other ota3-dev' '$TMP/out' && grep -qF 'left as it is' '$TMP/out' && grep -q 'aws_profile = \"other\"' '$H/catalog-sync.toml' && [ \$(grep -c '^aws_profile' '$H/catalog-sync.toml') -eq 9 ]"
inst_host; sed -i 's/aws_profile = "ota3-prod"/aws_profile = "mystery"/' "$TMP/catalog/config/catalog-sync.toml"; run install
check "sync config: a profile that is no PROFILE row stops before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'profile mystery of config/catalog-sync.toml is not a PROFILE row of dev' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; rm -f "$TMP/catalog/config/catalog-sync.toml"; run install
check "sync config: a missing repository config stops before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'catalog-sync.toml not found' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; sed -i '/aws_profile/d' "$TMP/catalog/config/catalog-sync.toml"; run install
check "sync config: a repository config without aws_profile lines stops before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'no aws_profile lines in' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; rm -f "$H/catalog-sync.toml"; run install
check "sync config: no config on the host stops before the installer" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'cannot read $H/catalog-sync.toml on the host' '$TMP/out' && [ ! -e '$FAKE/installer.log' ]"
inst_host; : >"$H/catalog-sync.toml"; printf 'x = 1\n' >"$H/catalog-sync.toml"; run install
check "sync config: a host config without any table stops before the installer" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'has no source, artifacts or robot_data table' '$TMP/out' && [ ! -e '$FAKE/installer.log' ]"


# purge, start, stop, restart, status with catalog-ctl
purge_host() { inst_host; run install; : >"$FAKE/calls.log"; rm -f "$FAKE/installer.log" "$FAKE/dpkg.log"; }
purge_host; run purge
check "purge: both packages removed, server first, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -n 'dpkg --purge' '$FAKE/dpkg.log' | head -1 | grep -q novarc-catalog-server && grep -qF 'package novarc-catalog-sync: removed' '$TMP/out' && grep -qF 'package novarc-catalog-server: removed' '$TMP/out'"
check "purge without --database never calls the installer" bash -c "[ ! -e '$FAKE/installer.log' ]"
run purge
check "purge again: both already removed, exit 0, no dpkg call" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && [ \$(grep -c 'already removed' '$TMP/out') -eq 2 ] && [ \$(grep -c -- '--purge' '$FAKE/dpkg.log') -eq 2 ]"
sed -i "s|^DPKG_LOCK_POLL_SECONDS=.*|DPKG_LOCK_POLL_SECONDS=1|" "$BC"
purge_host; echo 1 >"$H/lock.count"; run purge
check "purge: package lock held on the host: waits, then removes both" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'another package program is running' '$TMP/out' && [ \$(grep -c 'novarc-catalog-.*: removed' '$TMP/out') -eq 2 ]"
inst_host; echo 1 >"$H/lock.count"; run install
check "install: package lock held on the host: waits, then installs" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'another package program is running' '$TMP/out'"
purge_host; run purge --database
check "purge --database: drop runs first with --drop-data --yes, then dpkg --purge" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'catalog-install --drop-data --yes' '$FAKE/installer.log' && grep -qF 'database: removed' '$TMP/out' && grep -qF 'package novarc-catalog-server: removed' '$TMP/out'"
check "purge --database: the drop is logged before the first purge" bash -c "[ \$(grep -n 'database: removed' '$TMP/out' | cut -d: -f1) -lt \$(grep -n 'package novarc-catalog-server: removed' '$TMP/out' | cut -d: -f1) ]"
run purge --database
check "purge --database again: nothing to drop, exit 0, only already" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && [ \$(grep -c 'removed' '$TMP/out') -eq 3 ] && [ \$(grep -c 'already removed' '$TMP/out') -eq 3 ]"
touch "$TMP/DB.secrets"
run purge --database
check "purge --database after a plain purge: data left, exit 1, says to install" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'the data is still on the host' '$TMP/out' && ! grep -q 'database: already' '$TMP/out'"
rm -f "$TMP/DB.secrets"
purge_host; echo 1 >"$H/installer.rc"; run purge --database
check "purge --database: a failed drop stops before dpkg --purge and returns its code" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF -- '--drop-data failed with exit 1' '$TMP/out' && ! grep -qs -- '--purge' '$FAKE/dpkg.log'"
purge_host; touch "$FAKE/ssh.down"; run purge
check "purge on an unreachable host exits 1" has "purge: cannot reach dev-host over ssh as ec2-user" "$TMP/out"
reset; dev_ready; run --database check
check "--database with another command exits 2" bash -c "[ \"\$(cat '$TMP/rc')\" = 2 ] && grep -qF -- '--database is only for purge' '$TMP/out'"
for c in start stop restart; do
  reset; dev_ready; run $c
  check "$c: runs catalog-ctl $c all through sudo, prints its output" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qx 'catalog-ctl $c all' '$FAKE/ctl.log' && grep -qF 'ctl output: $c all' '$TMP/out' && grep -qF 'catalog-ctl $c all' '$FAKE/sudo.log'"
done
reset; dev_ready; run restart server
check "restart server passes the target" bash -c "grep -qx 'catalog-ctl restart server' '$FAKE/ctl.log'"
run stop sync
check "stop sync passes the target" bash -c "grep -qx 'catalog-ctl stop sync' '$FAKE/ctl.log'"
reset; dev_ready; echo 1 >"$H/ctl.rc"; run start
check "start: the exit code of catalog-ctl is returned" rc_is 1
for rc in 2 3; do reset; dev_ready; echo $rc >"$H/ctl.rc"; run stop; check "stop: catalog-ctl exit $rc is returned" rc_is $rc; done
reset; dev_ready; run start nothing
check "an unknown target exits 2 with no remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 2 ] && grep -qF 'unknown target nothing' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
run start server sync
check "two targets exit 2" rc_is 2
run check extra
check "a target after check exits 2" rc_is 2
reset; dev_ready; host_installed; run status
check "status runs catalog-ctl status all first and shows its lines" bash -c "grep -qx 'catalog-ctl status all' '$FAKE/ctl.log' && grep -qF 'ctl output: status all' '$TMP/out' && grep -qF 'ok catalog-ctl status all' '$TMP/out'"
reset; dev_ready; host_installed; echo 1 >"$H/ctl.rc"; run status
check "status: a catalog-ctl exit 1 is a failed fact, exit 1" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'fail catalog-ctl status all exited 1' '$TMP/out'"
check "--help lists start, stop, restart and purge" bash -c "PATH='$BIN' '$S' --help | grep -q 'start, stop, restart' && PATH='$BIN' '$S' --help | grep -q 'purge'"

# logs
reset; dev_ready; run logs
check "logs: runs catalog-ctl logs all, prints its output, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qx 'catalog-ctl logs all' '$FAKE/ctl.log' && grep -qF 'ctl output: logs all' '$TMP/out'"
run logs server --lines 50
check "logs server --lines 50 passes target and count" bash -c "grep -qx 'catalog-ctl logs server --lines 50' '$FAKE/ctl.log'"
run logs sync --follow --lines 5
check "logs passes --lines and --follow" bash -c "grep -qx 'catalog-ctl logs sync --lines 5 --follow' '$FAKE/ctl.log'"
run --lines 7 logs
check "logs: options may come before the command" bash -c "grep -qx 'catalog-ctl logs all --lines 7' '$FAKE/ctl.log'"
for rc in 1 2 3; do reset; dev_ready; echo $rc >"$H/ctl.rc"; run logs; check "logs: catalog-ctl exit $rc is returned" rc_is $rc; done
reset; dev_ready; echo 130 >"$H/ctl.rc"; run logs --follow
check "logs --follow: an interrupt (130) is exit 0" rc_is 0
echo 130 >"$H/ctl.rc"; run logs
check "logs without --follow: 130 stays 130" rc_is 130
reset; dev_ready; run logs nothing
check "logs: an unknown target exits 2 with no remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 2 ] && grep -qF 'unknown target nothing' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
for n in 0 abc -3 1.5; do run logs --lines "$n"; check "logs --lines $n exits 2 with no remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 2 ] && [ ! -e '$FAKE/calls.log' ]"; done
run logs --lines
check "logs --lines without a number exits 2" rc_is 2
run status --follow
check "--follow with another command exits 2" bash -c "[ \"\$(cat '$TMP/rc')\" = 2 ] && grep -qF 'only for logs' '$TMP/out'"
run check --lines 5
check "--lines with another command exits 2" rc_is 2
touch "$FAKE/ssh.down"; run logs
check "logs on an unreachable host exits 1" has "logs: cannot reach dev-host over ssh as ec2-user" "$TMP/out"
check "--help lists logs" bash -c "PATH='$BIN' '$S' --help | grep -q 'logs  '"

# config: profile file and credentials check
inst_host; run config
check "config on a bare host: profile file created, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'profile file: created' '$TMP/out' && [ \$(grep -c '^\[profile ' '$H/aws-config') -eq $PROFILES ] && [ \$(stat -c %a '$H/aws-config') = 600 ]"
check "config: every profile is checked as the service user with the profile file" bash -c "[ \$(grep -c 'sts get-caller-identity' '$FAKE/aws.log') -eq $PROFILES ] && grep -q 'AWS_CONFIG_FILE=$H/aws-config sts get-caller-identity --profile ota3-dev --region us-west-2' '$FAKE/aws.log' && grep -q 'sudo env HOME=$(dirname "$H") AWS_CONFIG_FILE=$H/aws-config aws sts' '$FAKE/sudo.log'"
check "config: one ok line per profile" bash -c "[ \$(grep -c 'ok profile .* gives credentials' '$TMP/out') -eq $PROFILES ]"
check "config: no work directory is left on the host" bash -c "! ls /tmp | grep -q '^catalog-host\\.'"
run config
check "config again: already, same checks, exit 0" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -qF 'profile file: already' '$TMP/out' && [ \$(grep -c 'sts get-caller-identity' '$FAKE/aws.log') -eq $((2 * PROFILES)) ]"
sed -i 's#^PROFILE=dev|ota3-dev|.*#PROFILE=dev|ota3-dev|arn:aws:iam::000000000000:role/changed#' "$C"; run config
check "config: a changed ARN rewrites the file and keeps a backup" bash -c "grep -q 'role/changed' '$H/aws-config' && ls '$H' | grep -q '^aws-config.bak-' && grep -qF 'profile file: created' '$TMP/out'"
inst_host; printf 'swr-test\ncat-prod\n' >"$H/nocreds"; run config
check "config: profiles without credentials exit 1, all are named, all are checked" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'fail profile swr-test gives no credentials: aws: [ERROR]: AccessDenied for swr-test' '$TMP/out' && grep -qF 'fail profile cat-prod gives no credentials' '$TMP/out' && [ \$(grep -c 'ok profile' '$TMP/out') -eq $((PROFILES - 2)) ]"
reset; dev_ready; run config
check "config with an empty ARN stops before any remote call" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'has no role ARN' '$TMP/out' && [ ! -e '$FAKE/calls.log' ]"
inst_host; : >"$FAKE/scp.fail"; run config
check "config: a failed upload exits 1, no credentials check" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && [ ! -e '$FAKE/aws.log' ] && ! ls /tmp | grep -q '^catalog-host\\.'"
inst_host; rm -f "$BIN/aws"; run config
check "config: no aws CLI on the host exits 1 and names the aws-cli command" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -qF 'run the aws-cli command first' '$TMP/out'"
inst_host; touch "$FAKE/ssh.down"; run config
check "config on an unreachable host exits 1" has "config: cannot reach dev-host over ssh as ec2-user" "$TMP/out"
inst_host; run config
check "config: no ARN in any ssh, scp or sudo argument or in the output" bash -c "! grep -q 'role/test' '$FAKE/calls.log' '$FAKE/sudo.log' '$TMP/out'"

source "$HERE/catalog-host-web.cases.sh"

DOC="$SRC/docs/CATALOG-HOST.md"
doc_state() {
  reset; dev_ready; fill_arns dev; repo_cfg; packaged_cfg; web_on; grep -E '^(ROBOT_DATA|RELEASE_NOTES)=dev[|]' "$SRC/catalog-host.conf" >>"$C"
  case "$1" in
    healthy) run --env dev install; host_installed ;;
    F1) reset; dev_ready ;;
    F2) drop_debs ;;
    F3) rm -f "$TMP/state/jwt-public.pem" ;;
    F4) echo 11 >"$H/installer.rc" ;;
    F5) touch "$H/badsig" ;;
    F6) echo ota3-dev >"$H/nocreds" ;;
    F7) touch "$FAKE/ssh.down" ;;
  esac
}
doc_rows() {
  awk -F'|' '/^<!-- scenario:/ { s=$0; sub(/^<!-- scenario: /, "", s); sub(/ -->$/, "", s); scn=s; next }
    /^\| .*`\.\/catalog-host\.sh/ { for (i = 2; i <= 6; i++) gsub(/^ +| +$/, "", $i); print scn "\t" $2 "\t" $5 "\t" $6 }' "$DOC"
}
doc_rows_run=0; doc_prev=""
while IFS=$'\t' read -r scn step cmd expected; do
  doc_rows_run=$((doc_rows_run + 1))
  name="${scn%% *}"
  if [ "${scn##* }" = each ]; then doc_state "$step"; elif [ "$name" != "$doc_prev" ]; then doc_state "$name"; fi
  doc_prev="$name"
  args="${cmd#\`./catalog-host.sh --env \"\$CLOUD_ENV\" }"; args="${args%%;*}"
  read -ra doc_args <<<"$args"
  run --env dev "${doc_args[@]}"
  sed -i 's/\x1b\[[0-9;]*m//g' "$TMP/out"
  while IFS= read -r frag; do
    frag="${frag#\`}"; frag="${frag%\`}"
    case "$frag" in
      "exit "[0-9]*) check "doc $name $step: $frag" rc_is "${frag#exit }" ;;
      *) check "doc $name $step: output has '$frag'" has "$frag" "$TMP/out" ;;
    esac
  done < <(grep -o '`[^`]*`' <<<"$expected")
done < <(doc_rows)
check "CATALOG-HOST.md: every catalog-host.sh row ran ($doc_rows_run)" test "$doc_rows_run" -eq "$(grep -c '^| .*`\./catalog-host\.sh' "$DOC")"

echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

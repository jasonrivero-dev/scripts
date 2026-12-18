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
cp "$SRC/catalog-host.sh" "$SRC/catalog-host.conf" "$SRC/build.conf" "$SRC/database.conf" "$R/catalog-server/"
S="$R/catalog-server/catalog-host.sh"
C="$R/catalog-server/catalog-host.conf"
PRISTINE="$TMP/catalog-host.conf.pristine"; cp "$C" "$PRISTINE"
BC="$R/catalog-server/build.conf"; DC="$R/catalog-server/database.conf"
cp "$BC" "$TMP/build.conf.pristine"; cp "$DC" "$TMP/database.conf.pristine"
H="$TMP/host"; DEBDIR="$TMP/catalog/target/debian"; DEBVER="$TMP/debver"; export H FAKE
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp basename wc tee test true timeout ls find tail; do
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
while [ $# -gt 0 ]; do case "$1" in -n) shift ;; -u) shift 2 ;; *) break ;; esac; done
echo "sudo $*" >>"$FAKE/sudo.log"
exec "$@"
X
cat >"$BIN/dpkg-query" <<'X'
#!/bin/bash
[ -s "$H/pkg" ] || exit 1
cat "$H/pkg"
X
cat >"$BIN/dpkg-deb" <<'X'
#!/bin/bash
cat "$DEBVER_FILE"
X
cat >"$BIN/systemctl" <<'X'
#!/bin/bash
case "$1" in
  is-enabled) [ "$(cat "$H/timer.enabled" 2>/dev/null)" = enabled ]; exit $? ;;
  is-active) [ "$(cat "$H/timer.active" 2>/dev/null)" = active ]; exit $? ;;
  start) echo "systemctl $*" >>"$FAKE/systemctl.log"; cp "$H/journal" "$H/journal.run" 2>/dev/null; exit "$(cat "$H/sync.rc" 2>/dev/null || echo 0)" ;;
esac
X
cat >"$BIN/journalctl" <<'X'
#!/bin/bash
cat "$H/journal.run" 2>/dev/null
X
cat >"$BIN/aws" <<'X'
#!/bin/bash
echo "AWS_CONFIG_FILE=${AWS_CONFIG_FILE:-} $*" >>"$FAKE/aws.log"
b=""; while [ $# -gt 0 ]; do [ "$1" = --bucket ] && b="$2"; shift; done
grep -qx "$b" "$H/denied" 2>/dev/null && exit 1
exit 0
X
cat >"$BIN/psql" <<'X'
#!/bin/bash
[ -e "$H/db" ] && echo 1
exit 0
X
cat >"$BIN/stat" <<'X'
#!/bin/bash
cat "$H/stat.out" 2>/dev/null || exit 1
X
for t in python3 pg_isready; do printf '#!/bin/bash\nexit 0\n' >"$BIN/$t"; done
cp "$BIN/psql" "$BIN/psql.keep"
export DEBVER_FILE="$DEBVER"
cat >"$BIN/scp" <<'X'
#!/bin/bash
echo "scp $*" >>"$FAKE/calls.log"
X
chmod +x "$BIN/ssh" "$BIN/scp" "$BIN/sudo" "$BIN/dpkg-query" "$BIN/dpkg-deb" "$BIN/systemctl" "$BIN/journalctl" "$BIN/aws" "$BIN/psql" "$BIN/stat" "$BIN/python3" "$BIN/pg_isready"

run() { PATH="$BIN" "$S" "$@" >"$TMP/out" 2>&1 </dev/null; echo $? >"$TMP/rc"; }
rc() { cat "$TMP/rc"; }
wipe() { [ -d "$1" ] && find "$1" -mindepth 1 -delete; return 0; }
drop_debs() { find "$DEBDIR" -name '*.deb' -delete; }
reset() {
  cp "$PRISTINE" "$C"; cp "$TMP/build.conf.pristine" "$BC"; cp "$TMP/database.conf.pristine" "$DC"
  wipe "$H"; wipe "$FAKE"; mkdir -p "$H" "$DEBDIR"; drop_debs; touch "$DEBDIR/novarc-catalog-sync_1.0.0_amd64.deb"; echo 1.0.0 >"$DEBVER"
  sed -i "s#^INSTALLED_CONFIG=.*#INSTALLED_CONFIG=$H/catalog-sync.toml#; s#^PROFILE_FILE=.*#PROFILE_FILE=$H/aws-config#" "$C"
  sed -i "s#^CATALOG_REPO=.*#CATALOG_REPO=$TMP/catalog#" "$BC"
  sed -i "s#^ENV_FILE=.*#ENV_FILE=$H/catalog.env#" "$DC"
  cp "$BIN/psql.keep" "$BIN/psql"
}
BUCKET_KEYS="swr-test swr-staging novai-test novai-prod cat-prod"
host_installed() { # a host with everything in place and a healthy sync
  local k
  echo 1.0.0 >"$H/pkg"; touch "$H/db" "$H/catalog.env" "$H/aws-config"; echo enabled >"$H/timer.enabled"; echo active >"$H/timer.active"
  echo "640 root:novarc" >"$H/stat.out"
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

reset; run check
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
check "config passes validation with every ARN set" has "config: not built yet" "$TMP/out"

reset; run --env nope check
check "unknown env exits 2" rc_is 2
check "unknown env message" has "unknown env nope" "$TMP/out"

reset; fill_arns dev; fill_arns prod; set_host prod prod-host ssh ec2-user us-west-2; run --env prod install
check "--env prod uses the prod host row" has "install: not built yet" "$TMP/out"
run check
check "default env stays dev" has "check: HOST dev has no ssh alias" "$TMP/out"
reset; dev_ready; fill_arns dev; set_host prod prod-host ssh ec2-user us-west-2; run --env prod config
check "--env prod config names a prod profile" has "config: PROFILE prod/ota3-dev has no role ARN" "$TMP/out"
reset; set_host prod prod-host ssh ec2-user us-west-2; fill_arns prod; run --env prod config
check "--env prod passes with the prod rows set" has "config: not built yet" "$TMP/out"
sed -i 's#^DEFAULT_ENV=.*#DEFAULT_ENV=prod#' "$C"; run install
check "DEFAULT_ENV selects the host" has "install: not built yet" "$TMP/out"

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
reset; dev_ready; run check
check "check on an empty host exits 1" rc_is 1
check "empty host: package missing" has "missing package novarc-catalog-sync" "$TMP/out"
check "empty host: database missing" has "missing database catalog" "$TMP/out"
check "empty host: env file missing" has "missing env file" "$TMP/out"
check "empty host: profile file missing" has "missing profile file" "$TMP/out"
check "empty host: timer missing" has "missing timer novarc-catalog-sync.timer enabled and active" "$TMP/out"
check "empty host: sudo and prerequisites are ok" bash -c "grep -q 'ok passwordless sudo for ec2-user' '$TMP/out' && grep -q 'ok prerequisite psql' '$TMP/out'"
reset; dev_ready; before="$(host_tree)"; run check
check "check changes nothing on the host" [ "$before" = "$(host_tree)" ]
check "check runs no sync" [ ! -e "$FAKE/systemctl.log" ]
reset; dev_ready; host_installed; run check
check "check on an installed host exits 0" rc_is 0
check "installed host: nothing missing" hasnt "missing" "$TMP/out"
reset; dev_ready; host_installed; touch "$H/nosudo"; run check
check "no passwordless sudo is reported" has "missing passwordless sudo for ec2-user" "$TMP/out"
reset; dev_ready; host_installed; find "$BIN" -name psql -delete; run check
check "a missing prerequisite is reported" has "missing prerequisite psql" "$TMP/out"
reset; dev_ready; touch "$FAKE/ssh.down"; run check
check "an unreachable host exits 1 with a message" has "check: cannot reach dev-host over ssh as ec2-user" "$TMP/out"

# status
reset; dev_ready; host_installed; run status
check "status on a healthy host exits 0" rc_is 0
check "status: package equals the local .deb" has "ok package novarc-catalog-sync 1.0.0 equals the local .deb" "$TMP/out"
check "status: config mode and owner" has "ok config $H/catalog-sync.toml is 640 root:novarc" "$TMP/out"
check "status: one readable line per bucket" bash -c "[ \"\$(grep -c 'readable with profile' '$TMP/out')\" = 5 ]"
check "status: timer enabled and active" has "ok timer novarc-catalog-sync.timer enabled and active" "$TMP/out"
check "status: sync exit 0" has "ok sync run exited 0" "$TMP/out"
check "status: one robot data line per bucket" bash -c "[ \"\$(grep -c 'reported, 0 failed' '$TMP/out')\" = 5 ]"
check "status runs exactly one sync" bash -c "[ \"\$(grep -c start '$FAKE/systemctl.log')\" = 1 ]"
check "bucket probe uses the profile file, profile and region" has "AWS_CONFIG_FILE=$H/aws-config s3api list-objects-v2 --bucket novarc-data-us-west-2-swr-test --max-items 1 --profile swr-test --region us-west-2" "$FAKE/aws.log"
check "bucket probe runs as the service user" has "sudo env AWS_CONFIG_FILE=$H/aws-config aws" "$FAKE/sudo.log"
reset; dev_ready; host_installed; echo novarc-data-us-west-2-swr-test >"$H/denied"; run status
check "a denied bucket exits 1" rc_is 1
check "a denied bucket is named" has "fail bucket swr-test (novarc-data-us-west-2-swr-test) not readable with profile swr-test" "$TMP/out"
reset; dev_ready; host_installed; echo 1 >"$H/sync.rc"; run status
check "a failed sync exits 1" rc_is 1
check "a failed sync reports its exit code" has "fail sync run exited 1" "$TMP/out"
reset; dev_ready; host_installed; sed -i "/'novai-test'/d" "$H/journal"; run status
check "a bucket with no robot data line fails" has "fail sync run has no robot data line for novai-test" "$TMP/out"
reset; dev_ready; host_installed; sed -i "s/0 failed/2 failed/" "$H/journal"; run status
check "a robot data line with failures fails" has "fail robot data 'cat-prod': 2 failed" "$TMP/out"
reset; dev_ready; host_installed; drop_debs; run status
check "no local .deb warns and does not fail" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'no local .deb to compare' '$TMP/out'"
reset; dev_ready; host_installed; echo 0.9.0 >"$H/pkg"; run status
check "a version different from the local .deb fails" has "fail package novarc-catalog-sync 0.9.0, local .deb 1.0.0" "$TMP/out"
reset; dev_ready; host_installed; echo "644 root:root" >"$H/stat.out"; run status
check "a wrong config mode fails" has "fail config $H/catalog-sync.toml is '644 root:root', expected 640 root:novarc" "$TMP/out"
reset; dev_ready; host_installed; echo inactive >"$H/timer.active"; run status
check "an inactive timer fails" has "fail timer novarc-catalog-sync.timer is not enabled and active" "$TMP/out"
reset; dev_ready; host_installed; : >"$H/catalog-sync.toml"; run status
check "a config with no robot_data tables fails" has "fail no [robot_data.*] tables in $H/catalog-sync.toml" "$TMP/out"
reset; dev_ready; touch "$FAKE/ssh.down"; run status
check "status on an unreachable host exits 1" has "status: cannot reach dev-host over ssh as ec2-user" "$TMP/out"

echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

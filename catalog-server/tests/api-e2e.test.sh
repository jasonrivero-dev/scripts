#!/usr/bin/env bash
# Tests api-e2e.sh with stub steps and a fake server on a private port. Never touches a real database, key or service.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; R="$TMP/repo"; export FAKE TMPDIR="$TMP"
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/api-e2e.sh" "$SRC/api-lib.sh" "$SRC/protected-lib.sh" "$SRC/api.conf" "$SRC/database.conf" "$SRC/robot-seed.conf" "$SRC/cat-ctl.conf" "$R/catalog-server/"
PORT=48481; export PORT
sed -i "s|^API_BIND=.*|API_BIND=127.0.0.1:$PORT|; s|^E2E_SERVER_WAIT_SECONDS=.*|E2E_SERVER_WAIT_SECONDS=3|; s|^E2E_SERVER_POLL_SECONDS=.*|E2E_SERVER_POLL_SECONDS=1|" "$R/catalog-server/api.conf"
E="$R/catalog-server/api-e2e.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink date basename rm touch wc tail mkdir mktemp sleep kill setsid jq python3 stat find; do ln -s "$(command -v "$t")" "$BIN/$t"; done
for s in api-keys.sh api-install.sh api-setup.sh api-token.sh robot-seed.sh; do
  cat >"$R/catalog-server/$s" <<'X'
#!/bin/bash
n="$(basename "$0")"; echo "$n $*" >>"$FAKE/calls.log"
k="${n%.sh}"
[ -f "$FAKE/fail_$k" ] && { echo "stub failure in $k" >&2; exit 4; }
exit 0
X
  chmod +x "$R/catalog-server/$s"
done
cat >"$R/catalog-server/api-run.sh" <<'X'
#!/bin/bash
echo "api-run.sh" >>"$FAKE/calls.log"; echo $$ >"$FAKE/run_pid"
[ -f "$FAKE/server_exits" ] && { echo "server stub exits" >&2; exit 3; }
exec python3 -c "
import os, socket, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', int(os.environ['PORT']))); s.listen(5)
open(os.environ['FAKE'] + '/server_up', 'w').close()
time.sleep(60)"
X
cat >"$R/catalog-server/api-client.sh" <<'X'
#!/bin/bash
echo "api-client.sh $*" >>"$FAKE/calls.log"
[ -f "$FAKE/server_up" ] || { echo "server was not running" >&2; exit 1; }
echo "[2026-12-22 10:00:00] [log] HTTP ${FAKE_CODE:-200} POST /robots/batch"
cat "$FAKE/reply.json"
[ "${FAKE_CODE:-200}" = 200 ]
X
chmod +x "$R/catalog-server/api-run.sh" "$R/catalog-server/api-client.sh"
cat >"$BIN/sudo" <<'X'
#!/bin/sh
exec "$@"
X
cat >"$BIN/journalctl" <<'X'
#!/bin/sh
echo "journalctl $*" >>"$FAKE/calls.log"
echo "unit journal line" >&2
X
cat >"$BIN/systemctl" <<'X'
#!/bin/bash
echo "systemctl $*" >>"$FAKE/calls.log"
case "$1" in
  is-active) [ -f "$FAKE/unit_active" ] ;;
  restart) [ -f "$FAKE/restart_fails" ] && exit 1
           [ -f "$FAKE/unit_exits" ] && { rm -f "$FAKE/unit_active"; exit 0; }
           [ -f "$FAKE/unit_pid" ] && kill "$(cat "$FAKE/unit_pid")" 2>/dev/null
           setsid "$(dirname "$0")/../repo/catalog-server/api-run.sh" >/dev/null 2>&1 </dev/null & echo $! >"$FAKE/unit_pid" ;;
esac
X
chmod +x "$BIN/sudo" "$BIN/journalctl" "$BIN/systemctl"
export PATH="$BIN"
CALLS="$FAKE/calls.log"
GOOD='{"found":[{"bucket":"synthetic-e2e","robot_id":"SYNTHETIC-1","bundles":[{"package":"novarc-bundle-tigmig-7","version":"7.0.2","in_catalog":true,"components":[{"package":"x"}]}]}],"not_found":[]}'
run() { bash "$E" "$@" >"$TMP/out" 2>&1 </dev/null; RC=$?; }
world() { rm -rf "${FAKE:?}"/*; : >"$CALLS"; printf '%s\n' "${1:-$GOOD}" >"$FAKE/reply.json"; unset FAKE_CODE; }
unit_stop() { [ ! -f "$FAKE/unit_pid" ] || kill -- "-$(cat "$FAKE/unit_pid")" 2>/dev/null; sleep 0.3; }
server_gone() { ! (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; }

check "help exits 0" bash -c "bash '$E' --help | grep -q 'robot-seed.sh remove'"
run --bogus; check "unknown option: exit 2" test "$RC" -eq 2

world; run
check "pass: exit 0 and says passed" bash -c "[ '$RC' -eq 0 ] && grep -q 'api: passed' '$TMP/out'"
check "pass: order keys, install, setup, token, server, seed, call, remove" bash -c "[ \"\$(awk '{printf \"%s|\", \$1}' '$CALLS')\" = 'api-keys.sh|api-install.sh|api-setup.sh|api-token.sh|systemctl|api-run.sh|robot-seed.sh|api-client.sh|robot-seed.sh|' ]"
check "pass: the call names the synthetic robot" has "api-client.sh robots synthetic-e2e:SYNTHETIC-1" "$CALLS"
check "pass: the robot is removed at the end" bash -c "tail -1 '$CALLS' | grep -q 'robot-seed.sh remove'"
check "pass: the server is stopped" server_gone
check "pass: no temporary file left" bash -c "shopt -s nullglob; f=('$TMP'/tmp.*); [ \${#f[@]} -eq 0 ]"

world '{"found":[],"not_found":[{"robot_id":"SYNTHETIC-1"}]}'; run
check "robot not found: exit 1, names it, robot still removed, server stopped" bash -c "[ '$RC' -eq 1 ] && grep -q 'is not in found' '$TMP/out' && tail -1 '$CALLS' | grep -q 'robot-seed.sh remove'" 
check "robot not found: server stopped" server_gone
world '{"found":[{"bucket":"synthetic-e2e","robot_id":"SYNTHETIC-1","bundles":[{"in_catalog":false,"components":[]}]}],"not_found":[]}'; run
check "bundle not in the catalog: exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'no bundle that is in the catalog' '$TMP/out'"
world; export FAKE_CODE=500; run; unset FAKE_CODE
check "HTTP 500: exit 1, call failed" bash -c "[ '$RC' -eq 1 ] && grep -q 'the call failed' '$TMP/out'"
check "HTTP 500: server stopped" server_gone

world; touch "$FAKE/fail_api-install"; run
check "a failing step: exit 1, names it, server never started, no seed" bash -c "[ '$RC' -eq 1 ] && grep -q 'step failed: api-install.sh' '$TMP/out' && ! grep -q 'api-run.sh' '$CALLS' && ! grep -q 'robot-seed.sh seed' '$CALLS'"
world; touch "$FAKE/server_exits"; run
check "server exits early: exit 1, its log shown" bash -c "[ '$RC' -eq 1 ] && grep -q 'exited before it listened' '$TMP/out' && grep -q 'server stub exits' '$TMP/out'"
world; touch "$FAKE/fail_robot-seed"; run
check "seed fails: exit 1, server stopped" bash -c "[ '$RC' -eq 1 ] && grep -q 'step failed: robot-seed.sh seed' '$TMP/out'"
check "seed fails: server stopped" server_gone

world; touch "$FAKE/unit_active"; run
check "active unit: restarted, own server not started, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'systemctl restart novarc-catalog-server.service' '$CALLS' && grep -q 'api: passed' '$TMP/out'"
check "active unit: the unit is left running, not stopped" bash -c "grep -q 'left running' '$TMP/out' && ! grep -qE 'systemctl (stop|disable)' '$CALLS' && [ \$(grep -c '^api-run.sh' '$CALLS') -eq 1 ]"
check "active unit: the call and the robot removal still happen" bash -c "grep -q 'api-client.sh robots' '$CALLS' && tail -1 '$CALLS' | grep -q 'robot-seed.sh remove'"
unit_stop
world; touch "$FAKE/unit_active" "$FAKE/restart_fails"; run
check "restart fails: exit 1, names it, robot removal still runs" bash -c "[ '$RC' -eq 1 ] && grep -q 'restart of novarc-catalog-server.service failed' '$TMP/out' && grep -q 'robot-seed.sh remove' '$CALLS'"
world; touch "$FAKE/unit_active" "$FAKE/unit_exits"; run
check "unit not active after restart: exit 1, journal shown" bash -c "[ '$RC' -eq 1 ] && grep -q 'exited before it listened' '$TMP/out' && grep -q 'unit journal line' '$TMP/out'"

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

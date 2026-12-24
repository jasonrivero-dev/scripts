#!/usr/bin/env bash
# Tests e2e.sh with stub phase scripts and a fake sudo. Runs nothing real.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; R="$TMP/repo"; export FAKE
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/e2e.sh" "$R/catalog-server/"
E="$R/catalog-server/e2e.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink date basename rm touch wc tail mkdir; do ln -s "$(command -v "$t")" "$BIN/$t"; done
for s in install-prerequisites.sh api-keys.sh local-install.sh local-test-db.sh cat-ctl.sh catalog-report.sh purge-catalog.sh robot-seed.sh api-e2e.sh installer-e2e.sh; do
  cat >"$R/catalog-server/$s" <<'X'
#!/bin/bash
n="$(basename "$0")"; echo "$n $*" >>"$FAKE/calls.log"
k="${n%.sh}"; [ "$n" = cat-ctl.sh ] && k="cat-ctl_$1"
[ -f "$FAKE/fail_$k" ] && { echo "stub failure in $k" >&2; exit 4; }
exit 0
X
  chmod +x "$R/catalog-server/$s"
done
cat >"$BIN/sudo" <<'X'
#!/bin/sh
echo "sudo $*" >>"$FAKE/sudo.log"
case "$1" in -n) [ -f "$FAKE/sudo_ok" ] ;; -v) exit 0 ;; *) exit 0 ;; esac
X
chmod +x "$BIN/sudo"
export PATH="$BIN"
CALLS="$FAKE/calls.log"
run() { bash "$E" "$@" >"$TMP/out" 2>&1 </dev/null; RC=$?; }
world() { rm -rf "${FAKE:?}"/*; touch "$FAKE/sudo_ok"; : >"$CALLS"; }

run -h; check "help exits 0 and names purge as never called" bash -c "[ '$RC' -eq 0 ] && grep -q 'purge-catalog.sh is never called' '$TMP/out'"
run --bogus; check "unknown option: exit 2" test "$RC" -eq 2
run --list
check "list: 21 phases with needs and commands" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -cE '^[0-9]+ ' '$TMP/out') -eq 21 ] && grep -q 'laptop-install .*sudo .*local-install.sh' '$TMP/out' && grep -q 'test-database .*sudo .*local-test-db.sh' '$TMP/out' && ! grep -qE 'setup-database|setup-api-role|api-setup' '$TMP/out' && grep -q 'api  *sudo .*api-e2e.sh' '$TMP/out' && grep -q 'prerequisites .*sudo .*install-prerequisites.sh' '$TMP/out' && grep -q 'aws .*browser' '$TMP/out' && grep -q 'installer  *host .*installer-e2e.sh' '$TMP/out'"
check "list: no phase calls purge" bash -c "! grep -q purge '$TMP/out'"

world; run
check "full run: exit 0" test "$RC" -eq 0
check "full run: exact order of commands" bash -c "[ \"\$(awk '{printf \"%s|\", \$0}' '$CALLS')\" = 'install-prerequisites.sh |cat-ctl.sh build|cat-ctl.sh build --deb|api-keys.sh |cat-ctl.sh install|cat-ctl.sh aws|cat-ctl.sh config|local-install.sh |local-test-db.sh |cat-ctl.sh access|cat-ctl.sh migrate|cat-ctl.sh test --stage fmt --stage lint --stage unit|cat-ctl.sh test --stage integration|cat-ctl.sh test --stage audit|cat-ctl.sh ingest|robot-seed.sh all|api-e2e.sh |cat-ctl.sh trigger|cat-ctl.sh status|catalog-report.sh |' ]"
check "full run: purge never called" bash -c "! grep -q purge '$CALLS'"
check "full run: summary lists every phase ok" bash -c "[ \$(grep -cE '^[a-z-]+ +ok \\(' '$TMP/out') -eq 20 ]"
check "full run: the host test is skipped, not run" bash -c "grep -qE '^installer +skipped' '$TMP/out' && ! grep -q installer-e2e '$CALLS'"
check "full run: says all finished" has "all selected phases finished" "$TMP/out"
check "full run: sudo checked for the 9 sudo phases only" bash -c "[ \$(grep -c '^sudo -n' '$FAKE/sudo.log') -eq 9 ]"
run
check "second full run: exit 0 again (every phase is its own idempotent command)" test "$RC" -eq 0

world; touch "$FAKE/fail_cat-ctl_build"; run
check "failure: exit 1" test "$RC" -eq 1
check "failure: names the failing phase and position" has "FAILED at phase build (2/21): cat-ctl.sh build" "$TMP/out"
check "failure: tells how to continue" has "--from build" "$TMP/out"
check "failure: later phases never run" bash -c "! grep -qE '^cat-ctl.sh (test|install|aws|ingest|status)|^catalog-report' '$CALLS' && [ \$(wc -l <'$CALLS' | tr -d ' ') -eq 2 ]"
check "failure: the stub's own message is shown" has "stub failure in cat-ctl_build" "$TMP/out"
check "failure: summary shows ok, FAILED and not run" bash -c "grep -qE '^prerequisites +ok' '$TMP/out' && grep -qE '^build +FAILED \\(exit 4\\)' '$TMP/out' && grep -qE '^report +not run' '$TMP/out'"
rm -f "$FAKE/fail_cat-ctl_build"; run --from build
check "after fixing: --from build continues, earlier phases skipped" bash -c "[ '$RC' -eq 0 ] && ! grep -q 'install-prerequisites' <(tail -n +0 '$TMP/out' | grep '== phase') && grep -qE '^prerequisites +skipped' '$TMP/out' && grep -qE '^report +ok' '$TMP/out'"
world; touch "$FAKE/fail_cat-ctl_build"; run
check "failure in the second phase: first ok, none after" bash -c "[ '$RC' -eq 1 ] && [ \$(wc -l <'$CALLS' | tr -d ' ') -eq 2 ]" 
world; touch "$FAKE/fail_install-prerequisites"; run
check "failure in the first phase: exit 1, one call" bash -c "[ '$RC' -eq 1 ] && [ \$(wc -l <'$CALLS' | tr -d ' ') -eq 1 ] && grep -q 'FAILED at phase prerequisites (1/21)' '$TMP/out'"

world; touch "$FAKE/fail_local-install"; run
check "failure in laptop-install: names it 8/21, tests and later phases never run" bash -c "[ '$RC' -eq 1 ] && grep -q 'FAILED at phase laptop-install (8/21): local-install.sh' '$TMP/out' && grep -q -- '--from laptop-install' '$TMP/out' && ! grep -q 'cat-ctl.sh test' '$CALLS' && [ \$(wc -l <'$CALLS' | tr -d ' ') -eq 8 ]"
world; rm -f "$FAKE/sudo_ok"; run --only laptop-install
check "laptop-install needs sudo: without a password or terminal it stops before running the script" bash -c "[ '$RC' -eq 1 ] && grep -q 'no terminal' '$TMP/out' && [ ! -s '$CALLS' ]"
world; run --only laptop-install,test-database
check "--only laptop-install,test-database: both scripts, no argument" bash -c "[ '$RC' -eq 0 ] && [ \"\$(awk '{printf \"%s|\", \$0}' '$CALLS')\" = 'local-install.sh |local-test-db.sh |' ]"

world; run --from migrate
check "--from migrate: the phases before it skipped" bash -c "[ '$RC' -eq 0 ] && ! grep -qE '^(install-prerequisites|local-install|cat-ctl.sh access)' '$CALLS' && head -1 '$CALLS' | grep -q 'cat-ctl.sh migrate'"
world; run --only ingest,access
check "--only: those phases only, in the usual order" bash -c "[ '$RC' -eq 0 ] && [ \"\$(awk '{printf \"%s|\", \$0}' '$CALLS')\" = 'cat-ctl.sh access|cat-ctl.sh ingest|' ]"
world; run --only installer
check "--only installer: runs the host test and nothing else" bash -c "[ '$RC' -eq 0 ] && [ \"\$(cat '$CALLS')\" = 'installer-e2e.sh ' ]"
world; run --only report
check "--only report: one phase, no sudo asked" bash -c "[ '$RC' -eq 0 ] && [ \$(wc -l <'$CALLS' | tr -d ' ') -eq 1 ] && ! test -e '$FAKE/sudo.log'"
world; run --from nonsense; check "--from unknown phase: exit 2, nothing run" bash -c "[ '$RC' -eq 2 ] && [ ! -s '$CALLS' ]"
run --only access,nonsense; check "--only unknown phase: exit 2, nothing run" bash -c "[ '$RC' -eq 2 ] && [ ! -s '$CALLS' ]"
run --from build --only ingest; check "--from with --only refused" test "$RC" -eq 2
run --from; check "--from without a value: exit 2" test "$RC" -eq 2

world; rm -f "$FAKE/sudo_ok"; run
check "sudo needs a password and there is no terminal: stops at the first sudo phase, nothing run" bash -c "[ '$RC' -eq 1 ] && grep -q 'no terminal' '$TMP/out' && [ ! -s '$CALLS' ] && grep -qE '^prerequisites +FAILED' '$TMP/out'"
world; rm -f "$FAKE/sudo_ok"; run --only migrate,build
check "phases that need no sudo run without it" bash -c "[ '$RC' -eq 0 ] && [ \$(wc -l <'$CALLS' | tr -d ' ') -eq 2 ]"
world; run --only aws --yes
check "browser phase with --yes: runs without a pause" bash -c "[ '$RC' -eq 0 ] && grep -q 'cat-ctl.sh aws' '$CALLS'"
world; run --only aws
check "browser phase without a terminal: runs, no pause" bash -c "[ '$RC' -eq 0 ] && ! grep -q 'Press Enter' '$TMP/out'"

check "phase arguments are fixed words: no value of any kind is passed" bash -c "! grep -E '[=:@/]' '$CALLS' | grep -v '^$' | grep -q ."
check "purge-catalog.sh is not a phase command of e2e.sh" bash -c "! grep -E '^ +\"[a-z-]+\\|' '$SRC/e2e.sh' | grep -q purge"

STALE='setup-database|setup-api-role|api-setup|api-install|PUBLIC_KEY_MODE|SERVER_CONF_MODE|LEEWAY_SECONDS|DB_MAX_CONNECTIONS|DB_CONNECT_TIMEOUT_SECS|API_INSTALL_MODE|API_GRANTS|PASSWORD_BYTES|SCRAM_ITERATIONS|LEGACY_CONF_DIR|LEGACY_SECRETS_FILE'
check "no file names a deleted script or a removed setting" bash -c "! grep -rEl '$STALE' '$SRC' --exclude-dir=local --exclude-dir=.git --exclude-dir=target --exclude=e2e.test.sh | grep -q ."
check "the deleted scripts are gone" bash -c "! ls '$SRC'/{setup-database,setup-api-role,api-setup,api-install}.sh '$SRC'/scram-verifier.py 2>/dev/null | grep -q ."

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

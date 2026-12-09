#!/usr/bin/env bash
# Tests robot-seed.sh with a fake psql on a private PATH. Never touches a real database.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; export BIN FAKE HOME="$TMP/home"
R="$TMP/repo"
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE" "$HOME" "$TMP/mk"
export TMPDIR="$TMP/mk"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/robot-seed.sh" "$SRC/robot-seed.conf" "$SRC/catalog-report.sh" "$SRC/report.conf" "$SRC/database.conf" "$SRC/protected-lib.sh" "$R/catalog-server/"
S="$R/catalog-server/robot-seed.sh"
sed -i "s|^SECRETS_FILE=.*|SECRETS_FILE=$TMP/etc/catalog/DB.secrets|" "$R/catalog-server/database.conf"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp chmod mv stat basename ls tail; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
cat >"$BIN/sudo" <<'X'
#!/bin/sh
exec "$@"
X
chmod +x "$BIN/sudo"
cat >"$BIN/psql" <<'X'
#!/bin/bash
n=$(( $(cat "$FAKE/n" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$FAKE/n"
echo "psql $*" >"$FAKE/args.$n"
cat >"$FAKE/sql.$n"
cp "$PGPASSFILE" "$FAKE/pgpass.seen" 2>/dev/null; echo "$PGPASSFILE" >"$FAKE/pgpass.path"
[ -f "$FAKE/fail.$n" ] && { echo "psql: error" >&2; exit 3; }
[ -f "$FAKE/out.$n" ] && cat "$FAKE/out.$n"
exit 0
X
chmod +x "$BIN/psql"
export PATH="$BIN"
SECDIR="$TMP/etc/catalog"; SECRETS="$SECDIR/DB.secrets"; PW="s3cr3t-Pw_0123456789"
world() { rm -rf "${FAKE:?}"/* "${TMP:?}/etc"; mkdir -p "$SECDIR"; printf 'CATALOG_DB_PASSWORD=%s\n' "$PW" >"$SECRETS"; cp "$SRC/robot-seed.conf" "$R/catalog-server/robot-seed.conf"; }
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }
calls() { cat "$FAKE/n" 2>/dev/null || echo 0; }
allsql() { cat "$FAKE"/sql.* 2>/dev/null; }

check "help exits 0, lists every command, shows the configured robot" bash -c "bash '$S' --help | grep -q 'seed' && bash '$S' -h | grep -q 'synthetic-e2e' && bash '$S' --help | grep -q 'remove'"
run; check "no command: exit 2" test "$RC" -eq 2
run frob; check "unknown command: exit 2" test "$RC" -eq 2
run seed --x; check "unknown option: exit 2" test "$RC" -eq 2
run verify --bundle luna; check "--bundle on verify: exit 2" test "$RC" -eq 2
for bad in "x;DROP" "a b" "'"; do world; run seed --bundle "$bad"; check "--bundle '$bad' refused: exit 2, psql never called" bash -c "[ '$RC' -eq 2 ] && [ \$(cat '$FAKE/n' 2>/dev/null || echo 0) -eq 0 ]"; done
world; run seed --version "1;DROP"; check "--version with SQL characters refused" test "$RC" -eq 2

world; echo "synthetic-seed" >"$FAKE/out.1"; run seed
check "seed when seeded: already seeded, exit 0, one read, no insert" bash -c "[ '$RC' -eq 0 ] && grep -q 'already seeded' '$TMP/out' && [ \$(cat '$FAKE/n') -eq 1 ] && ! grep -q INSERT '$FAKE'/sql.*"
world; echo "report-etag-abc" >"$FAKE/out.1"; run seed
check "seed when the robot exists and is not synthetic: refused, exit 1, nothing written" bash -c "[ '$RC' -eq 1 ] && grep -q 'not a synthetic robot' '$TMP/out' && ! grep -q INSERT '$FAKE'/sql.*"
world; : >"$FAKE/out.1"; echo "7|luna|1.2.3|5" >"$FAKE/out.2"; run seed
check "seed: exit 0, created, bundle and counts named" bash -c "[ '$RC' -eq 0 ] && grep -q 'created' '$TMP/out' && grep -q 'novarc-bundle-luna 1.2.3' '$TMP/out' && [ \$(cat '$FAKE/n') -eq 3 ]"
check "seed: the insert runs in one transaction with the catalog bundle id" bash -c "grep -q '^BEGIN;' '$FAKE/sql.3' && grep -q '^COMMIT;' '$FAKE/sql.3' && grep -q -- '-v bvid=7' '$FAKE/args.3'"
check "seed: writes the four tables it must and only those" bash -c "grep -oiE '(insert into|update|delete from) +[a-z_]+' '$FAKE/sql.3' | awk '{print tolower(\$NF)}' | sort -u | tr '\n' ' ' | grep -qx 'robot robot_snapshot robot_snapshot_entry '"
check "seed: the robot carries the marker and the synthetic bucket" bash -c "grep -q -- '-v sb=synthetic-e2e' '$FAKE/args.3' && grep -q -- '-v sid=SYNTHETIC-1' '$FAKE/args.3' && grep -q -- '-v marker=synthetic-seed' '$FAKE/args.3'"
check "seed: bundle choice defaults to the most components" has "ORDER BY count(*) DESC" "$FAKE/sql.2"
world; : >"$FAKE/out.1"; echo "7|luna|1.2.3|5" >"$FAKE/out.2"; run seed --bundle luna --version 1.2.3
check "seed --bundle --version: both reach the catalog query" bash -c "grep -q -- '-v bn=luna' '$FAKE/args.2' && grep -q -- '-v bv=1.2.3' '$FAKE/args.2'"
world; : >"$FAKE/out.1"; : >"$FAKE/out.2"; run seed --bundle nothing
check "seed with no matching bundle: exit 1, message, no insert" bash -c "[ '$RC' -eq 1 ] && grep -q 'no bundle version with components' '$TMP/out' && [ \$(cat '$FAKE/n') -eq 2 ]"
world; : >"$FAKE/out.1"; echo "7|luna|1.2.3|5" >"$FAKE/out.2"; touch "$FAKE/fail.3"; run seed
check "seed with a failing insert: exit 1, says nothing was stored" bash -c "[ '$RC' -eq 1 ] && grep -q 'nothing was stored' '$TMP/out' && ! grep -q 'created' '$TMP/out'"
world; touch "$FAKE/fail.1"; run seed
check "seed when the robot table is missing: hints at migrate" bash -c "[ '$RC' -eq 1 ] && grep -q 'migrate' '$TMP/out'"

world; echo "synthetic-seed" >"$FAKE/out.1"; printf '%s\n' 'one installed bundle, matched to the catalog|t' 'components installed at the pinned version: 3|t' 'curl is other|t' >"$FAKE/out.2"; run verify
check "verify all true: PASS lines, exit 0" bash -c "[ '$RC' -eq 0 ] && [ \$(grep -c 'PASS' '$TMP/out') -eq 3 ] && ! grep -q 'FAIL' '$TMP/out'"
check "verify reads the three views for the synthetic robot only" bash -c "for v in v_robot_bundle v_robot_component v_robot_other_package; do grep -q \"\$v WHERE bucket = :'sb' AND robot_id = :'sid'\" '$FAKE/sql.2' || exit 1; done"
check "verify is read only: no write word" bash -c "! grep -iwE 'insert|update|delete|drop|alter|create|truncate' '$FAKE/sql.2'"
world; echo "synthetic-seed" >"$FAKE/out.1"; printf '%s\n' 'a|t' 'b is wrong|f' >"$FAKE/out.2"; run verify
check "verify with one false: FAIL line, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'FAIL b is wrong' '$TMP/out' && grep -q 'PASS a' '$TMP/out'"
world; : >"$FAKE/out.1"; run verify
check "verify when not seeded: exit 1, says run seed" bash -c "[ '$RC' -eq 1 ] && grep -q 'run seed first' '$TMP/out' && [ \$(cat '$FAKE/n') -eq 1 ]"

world; echo "synthetic-seed" >"$FAKE/out.1"; : >"$FAKE/out.3"; run remove
check "remove: exit 0, removed, delete limited to bucket, id and marker" bash -c "[ '$RC' -eq 0 ] && grep -q 'removed' '$TMP/out' && grep -q \"DELETE FROM robot WHERE bucket = :'sb' AND robot_id = :'sid' AND report_etag = :'marker'\" '$FAKE/sql.2' && [ \$(cat '$FAKE/n') -eq 3 ]"
check "remove: only one DELETE, on robot (children go by cascade)" bash -c "[ \$(cat '$FAKE'/sql.* | grep -ci 'delete from') -eq 1 ]"
world; : >"$FAKE/out.1"; run remove
check "remove when gone: already removed, exit 0, no delete" bash -c "[ '$RC' -eq 0 ] && grep -q 'already removed' '$TMP/out' && ! grep -qi 'delete' '$FAKE'/sql.*"
world; echo "report-etag-abc" >"$FAKE/out.1"; run remove
check "remove a robot without the marker: refused, exit 1, no delete" bash -c "[ '$RC' -eq 1 ] && grep -q 'not a synthetic robot' '$TMP/out' && ! grep -qi 'delete' '$FAKE'/sql.*"
world; echo "synthetic-seed" >"$FAKE/out.1"; echo "synthetic-seed" >"$FAKE/out.3"; run remove
check "remove that leaves the robot behind: exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'still there' '$TMP/out'"

world; : >"$FAKE/out.1"; echo "7|luna|1.2.3|5" >"$FAKE/out.2"; echo "synthetic-seed" >"$FAKE/out.5"; printf '%s\n' 'x|t' >"$FAKE/out.6"; echo "synthetic-seed" >"$FAKE/out.7"; : >"$FAKE/out.9"
run all
check "all: seed, show (catalog-report --robot), verify, remove, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'created' '$TMP/out' && grep -q 'PASS x' '$TMP/out' && grep -q 'removed' '$TMP/out' && grep -q -- '-v rbucket=synthetic-e2e -v rid=SYNTHETIC-1' '$FAKE/args.4'"
world; : >"$FAKE/out.1"; echo "7|luna|1.2.3|5" >"$FAKE/out.2"; echo "synthetic-seed" >"$FAKE/out.5"; printf '%s\n' 'x|f' >"$FAKE/out.6"; echo "synthetic-seed" >"$FAKE/out.7"; : >"$FAKE/out.9"
run all
check "all with a failing check: the robot is still removed, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'FAIL x' '$TMP/out' && grep -q 'removed' '$TMP/out'"

check "no statement names a real robot bucket or a wildcard delete" bash -c "! grep -qE 'novarc-data-' '$FAKE'/sql.* '$FAKE'/args.* ; ! grep -iE 'delete from' '$FAKE'/sql.* | grep -v \"bucket = :'sb'\""
world; : >"$FAKE/out.1"; echo "7|luna|1.2.3|5" >"$FAKE/out.2"; run seed
check "password: not in any psql argument, SQL or output" bash -c "! grep -q '$PW' '$FAKE'/args.* '$FAKE'/sql.* '$TMP/out'"
check "pgpass file has host:port:db:role:password and is removed afterwards" bash -c "grep -q '127.0.0.1:5432:catalog:catalog:$PW' '$FAKE/pgpass.seen' && ! test -e \"\$(cat '$FAKE/pgpass.path')\""
world; sed -i 's/^SEED_BUCKET=.*/SEED_BUCKET=novarc-data-us-west-2-swr-test/' "$R/catalog-server/robot-seed.conf"; run seed
check "a real robot bucket name as SEED_BUCKET: refused, psql never called" bash -c "[ '$RC' -eq 1 ] && grep -q 'real robot bucket' '$TMP/out' && [ \$(cat '$FAKE/n' 2>/dev/null || echo 0) -eq 0 ]"
world; sed -i "s/^SEED_BUCKET=.*/SEED_BUCKET=a'b/" "$R/catalog-server/robot-seed.conf"; run seed
check "SEED_BUCKET with a quote: refused" test "$RC" -eq 1
world; rm -f "$SECRETS"; run seed
check "no secrets file: exit 1, says to run setup-database.sh, psql never called" bash -c "[ '$RC' -eq 1 ] && grep -q setup-database.sh '$TMP/out' && [ \$(cat '$FAKE/n' 2>/dev/null || echo 0) -eq 0 ]"
world; mv "$BIN/psql" "$BIN/psql.keep"; run seed; mv "$BIN/psql.keep" "$BIN/psql"
check "psql missing: exit 1 with install hint" bash -c "[ '$RC' -eq 1 ] && grep -q install-prerequisites '$TMP/out'"

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

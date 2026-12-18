#!/usr/bin/env bash
# Tests catalog-report.sh with a fake psql on a private PATH. Never touches a real database.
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
cp "$SRC/catalog-report.sh" "$SRC/database.conf" "$SRC/report.conf" "$SRC/protected-lib.sh" "$R/catalog-server/"
S="$R/catalog-server/catalog-report.sh"
sed -i "s|^SECRETS_FILE=.*|SECRETS_FILE=$TMP/etc/catalog/DB.secrets|" "$R/catalog-server/database.conf"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp chmod mv stat basename ls tail; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
rm -f "$BIN/cat"
cat >"$BIN/cat" <<'X'
#!/bin/sh
case "$*" in *DB.secrets*) [ -f "$FAKE/deny" ] && [ -z "${SUDO_MARK-}" ] && { echo "cat: Permission denied" >&2; exit 1; } ;; esac
exec /usr/bin/cat "$@"
X
chmod +x "$BIN/cat"
cat >"$BIN/sudo" <<'X'
#!/bin/sh
echo "sudo $*" >>"$FAKE/sudo.log"
SUDO_MARK=1 exec "$@"
X
chmod +x "$BIN/sudo"
cat >"$BIN/psql" <<'X'
#!/bin/bash
echo "psql $*" >"$FAKE/args.log"
echo "PGOPTIONS=${PGOPTIONS-}" >>"$FAKE/args.log"
cp "$PGPASSFILE" "$FAKE/pgpass.seen" 2>/dev/null; echo "$PGPASSFILE" >"$FAKE/pgpass.path"
stat -c '%a' "$PGPASSFILE" >"$FAKE/pgpass.mode"
cat >"$FAKE/sql.in"
[ -f "$FAKE/psql_fail" ] && { echo "psql: connection refused" >&2; exit 2; }
echo "== fake report output"
X
chmod +x "$BIN/psql"
export PATH="$BIN"
SECDIR="$TMP/etc/catalog"
SECRETS="$SECDIR/DB.secrets"
PW="s3cr3t-Pw_0123456789"
world() { rm -rf "${FAKE:?}"/* "${TMP:?}/etc"; mkdir -p "$SECDIR"; printf 'OTHER=1\nCATALOG_DB_PASSWORD=%s\n' "$PW" >"$SECRETS"; cp "$SRC/report.conf" "$R/catalog-server/report.conf"; }
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }

check "help exits 0 and lists --limit" bash -c "bash '$S' --help | grep -q -- '--limit' && bash '$S' -h >/dev/null"
run --bogus; check "unknown option: exit 2" test "$RC" -eq 2

world; run
check "default run: exit 0" test "$RC" -eq 0
check "default run: prints the psql output" has "fake report output" "$TMP/out"
SQL="$FAKE/sql.in"
for n in "1. Row counts per table" "2. Versions per source key and stage" "3. Bundles" "4. Pairs seen in more than one source" "5. artifact_state per kind and outcome" "6. Components" "7. Last sync runs" "8. Robots per bucket" "9. Bundle versions with no components" "10. Bundle versions per build_status"; do
  check "SQL has section: $n" has "== $n" "$SQL"
done
check "section 9 lists versions with no row in bundle_component" has "WHERE NOT EXISTS (SELECT 1 FROM bundle_component c WHERE c.bundle_version_id = v.id)" "$SQL"
check "section 10 counts per build_status, no status first" has "SELECT build_status, count(*) AS versions FROM bundle_version GROUP BY build_status ORDER BY build_status NULLS FIRST;" "$SQL"
check "SQL opens a READ ONLY transaction" has "BEGIN READ ONLY;" "$SQL"
check "SQL ends with ROLLBACK" bash -c "grep -v '^$' '$SQL' | tail -1 | grep -qx 'ROLLBACK;'"
check "session is read-only through PGOPTIONS" has "PGOPTIONS=-c default_transaction_read_only=on" "$FAKE/args.log"
check "every statement is SELECT, WITH, BEGIN or ROLLBACK" bash -c "
  grep -v '^[\\\\]' '$SQL' | awk 'BEGIN{RS=\";\"} {gsub(/^[ \t\n]+/,\"\"); if (\$0 != \"\") { split(\$0,w,/[ \t\n(]/); print toupper(w[1]) }}' | sort -u > '$TMP/verbs'
  cat '$TMP/verbs'; ! grep -vxE 'SELECT|WITH|BEGIN|ROLLBACK' '$TMP/verbs'"
check "SQL has no write or DDL word" bash -c "! grep -v '^[\\\\]' '$SQL' | grep -iwE 'insert|update|delete|drop|alter|create|truncate|grant|revoke|copy|vacuum|comment'"
check "SQL only reads the catalog tables" bash -c "grep -ioE '(from|join) +[a-z_]+' '$SQL' | awk '{print tolower(\$2)}' | sort -u | grep -vxE 'bundle|bundle_version|bundle_version_repository|bundle_component|release_note|sbom|artifact_state|source_state|sync_run|robot|robot_snapshot|robot_snapshot_entry|robot_package_change|parsed|newest|s'; test \$? -eq 1"
check "limit comes from report.conf (20)" has "LIMIT 20;" "$SQL"
check "ordering rule: final above its rc via Infinity" has "COALESCE(m[4]::numeric, 'Infinity'::numeric) DESC" "$SQL"
check "ordering rule: integers, not text" has "m[1]::numeric DESC, m[2]::numeric DESC, m[3]::numeric DESC" "$SQL"
check "password is not in the SQL" hasnt "$PW" "$SQL"
check "password is not on the psql command line" hasnt "$PW" "$FAKE/args.log"
check "password is not in the output" hasnt "$PW" "$TMP/out"
check "login uses the pgpass file with host:port:db:role:password" has "127.0.0.1:5432:catalog:catalog:$PW" "$FAKE/pgpass.seen"
check "pgpass file is 0600" has "600" "$FAKE/pgpass.mode"
check "pgpass file is removed afterwards" bash -c "! test -e \"\$(cat '$FAKE/pgpass.path')\""
check "connects with the configured host, port, role, database" bash -c "grep -q -- '-h 127.0.0.1 -p 5432 -U catalog -d catalog' '$FAKE/args.log'"

check "row counts include the four robot tables" bash -c "for t in robot robot_snapshot robot_snapshot_entry robot_package_change; do grep -q \"'\$t', count\" '$SQL' || exit 1; done"
check "help lists --robot" bash -c "bash '$S' --help | grep -q -- '--robot BUCKET:ROBOT_ID'"

world; run --robot swr-test:SWR-1915
RSQL="$FAKE/sql.in"
check "--robot: exit 0, psql output shown" bash -c "[ '$RC' -eq 0 ] && grep -q 'fake report output' '$TMP/out'"
check "--robot: bucket and id go in as psql variables, not in the SQL text" bash -c "grep -q -- '-v rbucket=swr-test -v rid=SWR-1915' '$FAKE/args.log' && ! grep -q 'SWR-1915' '$RSQL'"
for n in "== Robot" "== Bundles installed" "== Components of the matched bundles" "== Other software, not mapped" "== Last change records"; do
  check "--robot SQL has: $n" has "$n" "$RSQL"
done
check "--robot: the sections 1-8 are not printed" hasnt "== 1. Row counts" "$RSQL"
check "--robot: reads the three views" bash -c "for v in v_robot_bundle v_robot_component v_robot_other_package; do grep -q \"\$v\" '$RSQL' || exit 1; done"
check "--robot: other software ordered Novarc first, then by name" has "ORDER BY is_novarc DESC, name" "$RSQL"
check "--robot: every view and table read is filtered by bucket and robot" bash -c "[ \$(grep -c \"bucket = :'rbucket' AND robot_id = :'rid'\" '$RSQL') -eq 3 ] && grep -q \"r.bucket = :'rbucket' AND r.robot_id = :'rid'\" '$RSQL'"
check "--robot: still a READ ONLY transaction, no write word" bash -c "grep -q 'BEGIN READ ONLY;' '$RSQL' && grep -q 'default_transaction_read_only=on' '$FAKE/args.log' && ! grep -v '^[\\\\]' '$RSQL' | grep -iwE 'insert|update|delete|drop|alter|create|truncate|grant|revoke|copy'"
world; run --robot swr-test:SWR-1915 --limit 3
check "--robot with --limit: the change records use it" has "LIMIT 3;" "$FAKE/sql.in"
for bad in ":id" "b:" "b:i:j" "b:i;DROP TABLE robot" "b:i d" "b:'x" ""; do
  world; run --robot "$bad"
  check "--robot '$bad' refused: exit 2, psql never called" bash -c "[ '$RC' -eq 2 ] && ! test -e '$FAKE/args.log'"
done
world; run --robot swr-test --limit 4
check "--robot BUCKET lists the robots of the bucket, filtered by bucket, with the limit" bash -c "[ '$RC' -eq 0 ] && grep -q '== Robots of the bucket' '$FAKE/sql.in' && grep -q \"WHERE r.bucket = :'rbucket' ORDER BY r.robot_id LIMIT 4;\" '$FAKE/sql.in' && grep -q -- '-v rbucket=swr-test -v rid= ' '$FAKE/args.log' && ! grep -q '== Bundles installed' '$FAKE/sql.in'"
mkdir -p "$TMP/crepo/config"
printf '%s\n' '[[sources]]' 'key = "x"' 'bucket = "other-bucket"' '' '[robot_data.novai-test]' 'bucket = "novarc-data-us-west-2-novai-test"  # robots' 'aws_profile = "novai-test"' '' '[robot_data.swr-test]' 'bucket = "novarc-data-us-west-2-swr-test"' >"$TMP/crepo/config/catalog-sync.toml"
withconf() { printf 'CATALOG_REPO=%s\nSYNC_CONFIG=config/catalog-sync.toml\n' "$TMP/crepo" >"$R/catalog-server/cat-ctl.conf"; }
world; withconf; run --robot novai-test:ID1
check "--robot KEY:ID: the key is resolved to the bucket of the repo config" bash -c "[ '$RC' -eq 0 ] && grep -q -- '-v rbucket=novarc-data-us-west-2-novai-test -v rid=ID1' '$FAKE/args.log' && grep -q 'novai-test is the key of the bucket novarc-data-us-west-2-novai-test' '$TMP/out'"
world; withconf; run --robot swr-test
check "--robot KEY alone: resolved, the second table is not mixed up" has "-v rbucket=novarc-data-us-west-2-swr-test -v rid= " "$FAKE/args.log"
world; withconf; run --robot novarc-data-us-west-2-novai-test:ID1
check "--robot full bucket name: used as given, no resolve message" bash -c "grep -q -- '-v rbucket=novarc-data-us-west-2-novai-test -v rid=ID1' '$FAKE/args.log' && ! grep -q 'is the key of' '$TMP/out'"
world; withconf; run --robot synthetic-e2e:SYNTHETIC-1
check "--robot synthetic bucket: used as given" has "-v rbucket=synthetic-e2e -v rid=SYNTHETIC-1" "$FAKE/args.log"
world; withconf; run --robot unknown-key:ID1
check "--robot unknown key: used as given" has "-v rbucket=unknown-key -v rid=ID1" "$FAKE/args.log"
world; withconf; run --robot novai
check "--robot a prefix of a key is not a key: used as given" has "-v rbucket=novai " "$FAKE/args.log"
world; printf 'CATALOG_REPO=%s\nSYNC_CONFIG=config/missing.toml\n' "$TMP/crepo" >"$R/catalog-server/cat-ctl.conf"; run --robot novai-test:ID1
check "--robot with no repo config file: used as given, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q -- '-v rbucket=novai-test -v rid=ID1' '$FAKE/args.log'"
rm -f "$R/catalog-server/cat-ctl.conf"
world; run --robot; check "--robot without a value: exit 2" test "$RC" -eq 2

world; run --limit 5
check "--limit 5 reaches the SQL" bash -c "grep -c 'LIMIT 5;' '$SQL' | grep -qx 3"
check "--limit 5: no LIMIT 20 left" hasnt "LIMIT 20;" "$SQL"
world; sed -i 's/^REPORT_LIMIT=.*/REPORT_LIMIT=7/' "$R/catalog-server/report.conf"; run
check "default limit follows report.conf" has "LIMIT 7;" "$SQL"
for bad in abc -1 "1;DROP TABLE bundle" "" 1.5; do
  world; run --limit "$bad"
  check "--limit '$bad' refused: exit 2" test "$RC" -eq 2
  check "--limit '$bad' refused: psql never called" bash -c "! test -e '$FAKE/args.log'"
done
world; run --limit; check "--limit without a value: exit 2" test "$RC" -eq 2

world; touch "$FAKE/deny"; run
check "session not yet in the group: password read through sudo" bash -c "[ '$RC' -eq 0 ] && grep -q 'sudo cat $SECRETS' '$FAKE/sudo.log' && grep -q 'fake report output' '$TMP/out'"
check "through sudo: password still not on the command line or screen" bash -c "! grep -q '$PW' '$FAKE/args.log' '$TMP/out'"
world; run
check "session in the group: no sudo call" bash -c "! test -e '$FAKE/sudo.log'"
world; rm -f "$SECRETS"; run
check "no secrets file: exit 1" test "$RC" -eq 1
check "no secrets file: says to run setup-database.sh" has "setup-database.sh" "$TMP/out"
check "no secrets file: psql never called" bash -c "! test -e '$FAKE/args.log'"
world; printf 'OTHER=1\n' >"$SECRETS"; run
check "no password key: exit 1, psql never called" bash -c "[ '$RC' -eq 1 ] && ! test -e '$FAKE/args.log'"
world; touch "$FAKE/psql_fail"; run
check "psql failure: exit 1" test "$RC" -eq 1
check "psql failure: message names the next step" has "setup-database.sh --check" "$TMP/out"
check "psql failure: password still not printed" hasnt "$PW" "$TMP/out"
check "psql failure: pgpass file removed" bash -c "! test -e \"\$(cat '$FAKE/pgpass.path')\""
world; rm -f "$BIN/psql.keep"; mv "$BIN/psql" "$BIN/psql.keep"; run; mv "$BIN/psql.keep" "$BIN/psql"
check "psql missing: exit 1 with install hint" bash -c "[ '$RC' -eq 1 ] && grep -q install-prerequisites '$TMP/out'"

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

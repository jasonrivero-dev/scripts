#!/usr/bin/env bash
# Tests local-test-db.sh with a fake sudo and a fake psql on a private PATH. Creates nothing real.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; H="$TMP/host"; R="$TMP/repo"; export H
mkdir -p "$R/lib" "$R/catalog-server/lib" "$BIN" "$H"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/local-test-db.sh" "$SRC/cat-ctl.conf" "$SRC/database.conf" "$SRC/api.conf" "$R/catalog-server/"
cp "$SRC/lib/common.sh" "$R/catalog-server/lib/"
S="$R/catalog-server/local-test-db.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp basename wc tee test true ls; do ln -s "$(type -P "$t")" "$BIN/$t"; done
cat >"$BIN/sudo" <<'X'
#!/bin/bash
[ "$1" = -u ] && shift 2
exec "$@"
X
cat >"$BIN/psql" <<'X'
#!/bin/bash
sql=""; while [ $# -gt 0 ]; do [ "$1" = -c ] && sql="$2"; shift; done
[ -n "$sql" ] || sql="$(cat)"
echo "$sql" >>"$H/sql.log"
[ -e "$H/pg_down" ] && exit 2
case "$sql" in
  *"FROM pg_roles WHERE rolname='"*) r="${sql##*rolname=\'}"; r="${r%%\'*}"; [ -e "$H/role.$r" ] && echo 1 ;;
  *"FROM pg_database WHERE datname='"*) d="${sql##*datname=\'}"; d="${d%%\'*}"; [ -e "$H/db.$d" ] && echo 1 ;;
  *has_database_privilege*) a="${sql#*(\'}"; r="${a%%\'*}"; a="${a#*, \'}"; d="${a%%\'*}"; if [ -e "$H/connect.$r.$d" ]; then echo t; else echo f; fi ;;
  *"DROP DATABASE "*) d="${sql#*DROP DATABASE }"; d="${d%% *}"; [ -e "$H/fail_drop" ] && exit 1; rm -f "$H/db.$d" ;;
  *"CREATE DATABASE "*) d="${sql#*CREATE DATABASE }"; d="${d%% *}"; touch "$H/db.$d" ;;
  *"GRANT CONNECT ON DATABASE "*) a="${sql#*GRANT CONNECT ON DATABASE }"; d="${a%% *}"; r="${a##* }"; r="${r%;}"; touch "$H/connect.$r.$d" ;;
esac
exit 0
X
chmod +x "$BIN/sudo" "$BIN/psql"

run() { PATH="$BIN" "$S" "$@" >"$TMP/out" 2>&1 </dev/null; echo $? >"$TMP/rc"; }
rc_is() { [ "$(cat "$TMP/rc")" = "$1" ]; }
reset() { rm -rf "$H"; mkdir -p "$H"; touch "$H/role.catalog" "$H/role.catalog_api" "$H/db.catalog"; cp "$SRC/database.conf" "$R/catalog-server/database.conf"; }

check "bash -n local-test-db.sh" bash -n "$SRC/local-test-db.sh"
reset; run --help
check "--help exits 0 and prints Usage" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q Usage '$TMP/out'"
run --frob
check "unknown option exits 2" rc_is 2

reset; run
check "first run exits 0 and creates the database and the grant" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'database catalog_test: created' '$TMP/out' && grep -q 'catalog_api created CONNECT' '$TMP/out'"
check "the database is owned by the catalog role and closed to PUBLIC" bash -c "grep -q 'CREATE DATABASE catalog_test OWNER catalog' '$H/sql.log' && grep -q 'REVOKE CONNECT ON DATABASE catalog_test FROM PUBLIC' '$H/sql.log'"
run
check "second run exits 0 and prints only already" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'already exists' '$TMP/out' && grep -q 'already has CONNECT' '$TMP/out' && ! grep -q 'created' '$TMP/out'"
check "second run changes nothing: one CREATE and one GRANT in the whole log" bash -c "[ \"\$(grep -c 'CREATE DATABASE' '$H/sql.log')\" = 1 ] && [ \"\$(grep -c 'GRANT CONNECT' '$H/sql.log')\" = 1 ]"
reset; rm -f "$H/role.catalog"; run
check "no catalog role: exit 1, says to run local-install.sh, nothing created" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -q 'run ./local-install.sh first' '$TMP/out' && [ ! -e '$H/db.catalog_test' ]"
reset; rm -f "$H/role.catalog_api"; run
check "no read-only role: exit 1" rc_is 1
reset; touch "$H/db.catalog_test"; run
check "database present, grant missing: only the grant is created" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'already exists' '$TMP/out' && grep -q 'created CONNECT' '$TMP/out'"
reset; sed -i 's/^DB_TEST_NAME=.*/DB_TEST_NAME=/' "$R/catalog-server/database.conf"; run
check "an empty DB_TEST_NAME is a no-op" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'no test database configured' '$TMP/out' && [ ! -e '$H/db.catalog_test' ]"

reset; touch "$H/db.catalog_test"; run --drop
check "--drop removes the test database only" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'database catalog_test: removed' '$TMP/out' && [ ! -e '$H/db.catalog_test' ] && [ -e '$H/db.catalog' ]"
run --drop
check "--drop again: already absent, one DROP in the whole log" bash -c "[ \"\$(cat '$TMP/rc')\" = 0 ] && grep -q 'already absent' '$TMP/out' && [ \"\$(grep -c 'DROP DATABASE' '$H/sql.log')\" = 1 ]"
reset; rm -f "$H/role.catalog" "$H/role.catalog_api"; run --drop
check "--drop works when the roles are gone" rc_is 0
reset; touch "$H/pg_down"; run --drop
check "--drop with PostgreSQL down: exit 1, never 'already absent'" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && ! grep -q 'already absent' '$TMP/out'"
reset; touch "$H/db.catalog_test" "$H/fail_drop"; run --drop
check "--drop refused by PostgreSQL: exit 1" rc_is 1
reset; sed -i 's/^DB_TEST_NAME=.*/DB_TEST_NAME=catalog/' "$R/catalog-server/database.conf"; run --drop
check "--drop refuses the real database" bash -c "[ \"\$(cat '$TMP/rc')\" = 1 ] && grep -q refusing '$TMP/out' && [ -e '$H/db.catalog' ]"

echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

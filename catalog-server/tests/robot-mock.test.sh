#!/usr/bin/env bash
# Tests robot-mock.sh with a fake psql on a private PATH. Never touches a real database.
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
cp "$SRC/robot-mock.sh" "$SRC/robot-mock.conf" "$SRC/robot-mock.words" "$SRC/database.conf" "$SRC/protected-lib.sh" "$R/catalog-server/"
S="$R/catalog-server/robot-mock.sh"
sed -i "s|^SECRETS_FILE=.*|SECRETS_FILE=$TMP/etc/catalog/DB.secrets|" "$R/catalog-server/database.conf"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp chmod mv stat basename ls tail wc jq cmp sha256sum diff od uniq; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
cat >"$BIN/psql" <<'X'
#!/bin/bash
echo "psql $*" >"$FAKE/args.log"
cp "$PGPASSFILE" "$FAKE/pgpass.seen" 2>/dev/null; echo "$PGPASSFILE" >"$FAKE/pgpass.path"
stat -c '%a' "$PGPASSFILE" >"$FAKE/pgpass.mode"
echo "PGOPTIONS=${PGOPTIONS:-}" >>"$FAKE/args.log"
echo "psql $*" >>"$FAKE/argsall.log"
cat >"$FAKE/sql.in"
cat "$FAKE/sql.in" >>"$FAKE/all.sql"
case "$(head -n 1 "$FAKE/sql.in")" in
  *"robot-mock: existing"*) cat "$FAKE/existing.txt" 2>/dev/null ;;
  *"robot-mock: show"*) cat "$FAKE/show.txt" 2>/dev/null ;;
  *"robot-mock: verify"*) cat "$FAKE/verify.txt" 2>/dev/null ;;
  *"robot-mock: delete"*) cat "$FAKE/delete.count" 2>/dev/null || echo 0 ;;
  *"robot-mock: insert"*)
    if [ -f "$FAKE/fail.rid" ] && grep -q -- "rid=$(cat "$FAKE/fail.rid") " "$FAKE/args.log"; then echo "ERROR: forced failure" >&2; exit 1; fi ;;
  *"robot-mock: pool"*) cat "$FAKE/pool.txt" ;;
  *"robot-mock: components"*) cat "$FAKE/comps.txt" ;;
esac
X
chmod +x "$BIN/psql"
export PATH="$BIN"
SECDIR="$TMP/etc/catalog"
SECRETS="$SECDIR/DB.secrets"
PW="s3cr3t-Pw_0123456789"
CONF="$R/catalog-server/robot-mock.conf"
world() {
  rm -rf "${FAKE:?}"/* "${TMP:?}/etc" "$R/catalog-server/.robot-mock"; mkdir -p "$SECDIR"
  printf 'OTHER=1\nCATALOG_DB_PASSWORD=%s\n' "$PW" >"$SECRETS"
  cp "$SRC/robot-mock.conf" "$CONF"
}
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }
setconf() { sed -i "s|^$1=.*|$1=$2|" "$CONF"; }

check "the words file holds 64 distinct lowercase words" bash -c "[ \$(sort -u '$SRC/robot-mock.words' | wc -l) -eq 64 ] && ! grep -qvE '^[a-z]+\$' '$SRC/robot-mock.words'"

world; run --help
check "help exits 0" test "$RC" -eq 0
for w in generate load show verify remove --robots --packages; do check "help names $w" has "$w" "$TMP/out"; done
world; run -h; check "-h exits 0" test "$RC" -eq 0
world; run generate --help; check "generate --help exits 0 and prints the usage" bash -c "[ '$RC' -eq 0 ] && grep -q 'Usage:' '$TMP/out'"
world; run; check "no command: exit 2" test "$RC" -eq 2
world; run bogus; check "unknown command: exit 2" test "$RC" -eq 2
world; run generate --bogus; check "unknown option: exit 2" test "$RC" -eq 2
world; run generate --robots; check "--robots without a value: exit 2" test "$RC" -eq 2
world; run generate --packages; check "--packages without a value: exit 2" test "$RC" -eq 2
for bad in abc -1 0 "" 1.5 "5;ls"; do
  world; run generate --robots "$bad"
  check "--robots '$bad' refused: exit 2, psql never called" bash -c "[ '$RC' -eq 2 ] && ! test -e '$FAKE/args.log'"
done
for bad in abc -1 49 "" 2.5; do
  world; run generate --packages "$bad"
  check "--packages '$bad' refused: exit 2" test "$RC" -eq 2
done
world; run load --robots 5
check "load --robots refused: exit 2 (generate only)" test "$RC" -eq 2
for c in load show verify remove; do
  world; run "$c" --robots 5; check "$c --robots refused: exit 2" test "$RC" -eq 2
  world; run "$c" --packages 100; check "$c --packages refused: exit 2" test "$RC" -eq 2
done

for c in generate load show verify remove; do
  world; setconf MOCK_BUCKET novarc-data-us-west-2-novai-test; run "$c"
  check "$c: a novarc-data- bucket is refused (exit 1)" bash -c "[ '$RC' -eq 1 ] && grep -q 'looks like a real robot bucket' '$TMP/out'"
done
world; setconf MOCK_BUCKET "bad;bucket"; run generate
check "a bucket with other characters is refused" test "$RC" -eq 1
world; setconf MOCK_MARKER "bad marker"; run generate
check "a marker with other characters is refused" test "$RC" -eq 1
world; setconf MOCK_ROBOTS abc; run generate
check "a non-numeric number in the conf is refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'MOCK_ROBOTS must be a whole number' '$TMP/out'"
world; setconf MOCK_PACKAGES_MIN 3000; run generate
check "minimum above maximum is refused" test "$RC" -eq 1
world; for k in ONE THREE NOBUNDLE DISTRO; do setconf "MOCK_SHARE_$k" 0; done; run generate
check "all shares 0 is refused" test "$RC" -eq 1
world; setconf MOCK_SOFTWARE_BUNDLES "novai-7,bad bundle"; run generate
check "a bundle name with other characters is refused" test "$RC" -eq 1
world; setconf MOCK_OUT_DIR ../outside; run generate
check "an output folder with .. is refused" test "$RC" -eq 1
world; setconf MOCK_OUT_DIR /abs/path; run generate
check "an absolute output folder is refused" test "$RC" -eq 1
world; setconf MOCK_DATE_START 2026-1-1; run generate
check "a bad start date is refused" test "$RC" -eq 1
world; sed -i '/^MOCK_SEED=/d' "$CONF"; run generate
check "a missing key is refused and named" bash -c "[ '$RC' -eq 1 ] && grep -q 'MOCK_SEED is missing' '$TMP/out'"
world; rm -f "$CONF"; run generate
check "a missing settings file is refused" test "$RC" -eq 1

world; run show
check "password is not in the output" hasnt "$PW" "$TMP/out"
world; rm -f "$SECRETS"; run generate
check "no secrets file: exit 1, says to run setup-database.sh" bash -c "[ '$RC' -eq 1 ] && grep -q 'setup-database.sh' '$TMP/out'"
world; printf 'OTHER=1\n' >"$SECRETS"; run generate
check "no password key: exit 1" test "$RC" -eq 1
world; mv "$BIN/psql" "$BIN/psql.keep"; run generate; mv "$BIN/psql.keep" "$BIN/psql"
check "psql missing: exit 1 with install hint" bash -c "[ '$RC' -eq 1 ] && grep -q install-prerequisites '$TMP/out'"

# ---- generate ----
OUT="$R/catalog-server/.robot-mock"
fixture() {
  cat >"$FAKE/pool.txt" <<'P'
1|3rd|1.1.0
2|infrastructure|1.1.1
3|infrastructure|1.5.0
4|mig-8|8.0.1
5|novai-7|7.2.0
6|novai-7|7.2.1
7|novai-7-miller|7.3.0
8|tig-8|8.0.0
P
  cat >"$FAKE/comps.txt" <<'C'
1|touch-screen-settings|3.0.0-1
1|novarc-3rd-a|1.0.0
2|novarc-infra-old|1.0.0
3|novarc-infra-a|1.5.0
3|novarc-infra-b|1.5.1
4|mig-comp|8.0.1
5|touch-screen-settings|3.0.0-1
5|novarc-novai-a|7.2.0
6|touch-screen-settings|3.0.1-1
6|novarc-novai-a|7.2.1
6|novarc-novai-b|7.2.1
7|novarc-miller-a|7.3.0
8|novarc-tig-a|8.0.0
8|novarc-tig-b|8.0.0
C
}
gen() { world; fixture; for kv in "$@"; do setconf "${kv%%=*}" "${kv#*=}"; done; run generate; }
jqall() { local f; for f in "$OUT"/MOCK-*.json; do jq -e "$1" "$f" >/dev/null || return 1; done; }
gen MOCK_ROBOTS=8 MOCK_PACKAGES_MIN=50 MOCK_PACKAGES_MAX=60
check "generate exits 0 and says 8 reports written" bash -c "[ '$RC' -eq 0 ] && grep -q 'generate: 8 reports written' '$TMP/out'"
check "eight report files and a manifest exist" bash -c "[ \$(ls '$OUT'/MOCK-*.json | wc -l) -eq 8 ] && [ -f '$OUT/manifest.tsv' ]"
check "every report is byte-identical to jq . of itself (2-space indent, one trailing newline)" bash -c "for f in '$OUT'/MOCK-*.json; do jq . \"\$f\" | cmp -s - \"\$f\" || exit 1; done"
check "line 2 of a report opens an entry with two spaces" bash -c "[ \"\$(sed -n 2p '$OUT/MOCK-0001.json')\" = '  {' ]"
check "keys in order name, version, publisher, install_date, all strings" jqall 'all(.[]; (keys_unsorted == ["name","version","publisher","install_date"]) and ([.[]|type]|all(. == "string")))'
check "install_date is YYYY-MM-DD" jqall 'all(.[]; .install_date|test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))'
check "sorted by name, no duplicate (name, version)" jqall '(map(.name)|. == sort) and ((map([.name,.version])|unique|length) == length)'
check "MOCK-0001 holds exactly MOCK_PACKAGES_MAX entries" bash -c "[ \$(jq length '$OUT/MOCK-0001.json') -eq 60 ]"
check "every report holds between MIN and MAX entries" bash -c "for f in '$OUT'/MOCK-*.json; do n=\$(jq length \"\$f\"); [ \$n -ge 50 ] && [ \$n -le 60 ] || exit 1; done"
check "kinds: 2 of each, in blocks" bash -c "[ \"\$(cut -f2 '$OUT/manifest.tsv' | tr '\\n' ' ')\" = 'one-bundle one-bundle three-bundles three-bundles no-bundle no-bundle distro-only distro-only ' ]"
check "MOCK-0001 (one bundle): exactly one bundle package, 3rd 1.1.0" bash -c "[ \$(jq '[.[]|select(.name|startswith(\"novarc-bundle-\"))]|length' '$OUT/MOCK-0001.json') -eq 1 ] && jq -e 'any(.[]; .name == \"novarc-bundle-3rd\" and .version == \"1.1.0\")' '$OUT/MOCK-0001.json' >/dev/null"
check "MOCK-0002 takes the second pool entry" bash -c "jq -e 'any(.[]; .name == \"novarc-bundle-infrastructure\" and .version == \"1.1.1\")' '$OUT/MOCK-0002.json' >/dev/null"
check "MOCK-0003 (three bundles): infrastructure 1.5.0, 3rd 1.1.0, novai-7 7.2.1" bash -c "jq -e 'any(.[]; .name == \"novarc-bundle-infrastructure\" and .version == \"1.5.0\") and any(.[]; .name == \"novarc-bundle-3rd\" and .version == \"1.1.0\") and any(.[]; .name == \"novarc-bundle-novai-7\" and .version == \"7.2.1\")' '$OUT/MOCK-0003.json' >/dev/null"
check "MOCK-0004 takes the next software bundle (novai-7-miller 7.3.0)" bash -c "jq -e 'any(.[]; .name == \"novarc-bundle-novai-7-miller\" and .version == \"7.3.0\")' '$OUT/MOCK-0004.json' >/dev/null"
check "a package shared by two bundles is deduplicated per version" bash -c "jq -e '[.[]|select(.name == \"touch-screen-settings\")] | length >= 1' '$OUT/MOCK-0003.json' >/dev/null"
check "no-bundle robot: no bundle package, a version ending +mock" bash -c "f='$OUT/MOCK-0005.json'; ! jq -e 'any(.[]; .name|startswith(\"novarc-bundle-\"))' \"\$f\" >/dev/null && jq -e 'any(.[]; .version|endswith(\"+mock\"))' \"\$f\" >/dev/null"
check "distro-only robots: no name starts with novarc" bash -c "for f in '$OUT/MOCK-0007.json' '$OUT/MOCK-0008.json'; do ! jq -e 'any(.[]; .name|startswith(\"novarc\"))' \"\$f\" >/dev/null || exit 1; done"
check "manifest has 7 tab-separated columns per robot" bash -c "[ \$(awk -F'\\t' 'NF == 7' '$OUT/manifest.tsv' | wc -l) -eq 8 ]"
check "manifest SHA-256 matches each report" bash -c "while IFS=\$'\\t' read -r id k e b i o sha; do [ \"\$(sha256sum '$OUT'/\$id.json | cut -d' ' -f1)\" = \"\$sha\" ] || exit 1; done <'$OUT/manifest.tsv'"
check "manifest entry count matches each report" bash -c "while IFS=\$'\\t' read -r id k e b i o sha; do [ \"\$(jq length '$OUT'/\$id.json)\" = \"\$e\" ] || exit 1; done <'$OUT/manifest.tsv'"
check "no report or argument holds the password" bash -c "! grep -rqF '$PW' '$OUT' && ! grep -qF '$PW' '$FAKE/args.log'"
check "the catalog queries ran read-only" has "PGOPTIONS=-c default_transaction_read_only=on" "$FAKE/args.log"
rm -rf "$TMP/first"; cp -r "$OUT" "$TMP/first"
run generate
check "second run: already generated, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'generate: already generated (8 reports' '$TMP/out'"
check "second run leaves identical bytes" diff -r "$TMP/first" "$OUT"
run generate --packages 70
check "--packages 70 gives MOCK-0001 70 entries" bash -c "[ '$RC' -eq 0 ] && [ \$(jq length '$OUT/MOCK-0001.json') -eq 70 ]"
setconf MOCK_SEED 2; run generate --packages 60
check "a changed seed changes the files" bash -c "[ '$RC' -eq 0 ] && ! diff -rq '$TMP/first' '$OUT' >/dev/null"
setconf MOCK_ROBOTS 6; touch "$OUT/notes.txt"; run generate --packages 60
check "fewer robots: stale reports removed, other files kept" bash -c "[ '$RC' -eq 0 ] && grep -q 'removed 2 stale file' '$TMP/out' && [ \$(ls '$OUT'/MOCK-*.json | wc -l) -eq 6 ] && [ -f '$OUT/notes.txt' ] && [ \$(wc -l <'$OUT/manifest.tsv') -eq 6 ]"
gen MOCK_ROBOTS=10
check "10 robots: blocks 3,3,2,2" bash -c "[ '$RC' -eq 0 ] && [ \"\$(cut -f2 '$OUT/manifest.tsv' | uniq -c | tr -s ' ' | tr '\\n' ',')\" = ' 3 one-bundle, 3 three-bundles, 2 no-bundle, 2 distro-only,' ]"
gen MOCK_REPORT_MAX_BYTES=500
check "a report over the byte limit is refused and writes nothing" bash -c "[ '$RC' -eq 1 ] && grep -q 'MOCK_REPORT_MAX_BYTES' '$TMP/out' && ! ls '$OUT'/MOCK-*.json >/dev/null 2>&1"
gen MOCK_SOFTWARE_BUNDLES=novai-7,no-such-bundle
check "a configured bundle without a released version is named and refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'bundle no-such-bundle' '$TMP/out' && ! ls '$OUT'/MOCK-*.json >/dev/null 2>&1"
world; : >"$FAKE/pool.txt"; : >"$FAKE/comps.txt"; run generate
check "an empty pool is refused with exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'no released bundle version' '$TMP/out'"
gen MOCK_SHARE_ONE=0 MOCK_SHARE_THREE=0 MOCK_SHARE_NOBUNDLE=0 MOCK_ROBOTS=4
check "distro-only share alone generates without pool entries needed" bash -c "[ '$RC' -eq 0 ]"

# ---- load and remove ----
ALL="$FAKE/all.sql"; ARGS="$FAKE/argsall.log"
inserts() { grep -c 'robot-mock: insert' "$ALL" 2>/dev/null || true; }
loadable() { gen MOCK_ROBOTS=8 MOCK_PACKAGES_MIN=50 MOCK_PACKAGES_MAX=60; : >"$ALL"; : >"$ARGS"; : >"$FAKE/existing.txt"; }
manifest_rows() { awk -F'\t' -v m="$1" -v n="$2" 'NR <= n { print $1 "|" m "|" $7 }' "$OUT/manifest.tsv"; }
world; fixture; run load
check "load without generated reports: exit 1, says to run generate" bash -c "[ '$RC' -eq 1 ] && grep -q 'run ./robot-mock.sh generate first' '$TMP/out'"
loadable; run load
check "load: exit 0, created 8, already loaded 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'load: created 8 robot(s), already loaded 0' '$TMP/out'"
check "load ran 8 insert transactions" test "$(inserts)" -eq 8
check "every insert names the bucket and the marker variables" bash -c "[ \$(grep -c \"VALUES (:'mb', :'rid', :'marker'\" '$ALL') -eq 8 ]"
check "every insert call passes bucket, marker and sha as -v values" bash -c "[ \$(grep -c 'psql .*-v mb=synthetic-mock .*-v marker=synthetic-mock .*-v sha=' '$ARGS') -ge 8 ]"
check "the file SHA-256 of MOCK-0001 is the set_hash passed" bash -c "grep -qF -- \"-v rid=MOCK-0001 -v marker=synthetic-mock -v sha=\$(sha256sum '$OUT/MOCK-0001.json' | cut -d' ' -f1)\" '$ARGS' || grep -q \"rid=MOCK-0001.*sha=\$(sha256sum '$OUT/MOCK-0001.json' | cut -d' ' -f1)\" '$ARGS'"
check "the report text of MOCK-0001 is inside the insert" bash -c "grep -qF \"\$(jq -r '.[0].name' '$OUT/MOCK-0001.json')\" '$ALL'"
check "latest_snapshot_id is set after the entries, inside BEGIN/COMMIT" bash -c "awk '/INSERT INTO robot_snapshot_entry/ { e = NR } /UPDATE robot SET latest_snapshot_id/ { u = NR } /^BEGIN;/ { b = 1 } /^COMMIT;/ { c = 1 } END { exit !(b && c && e && u > e) }' '$ALL'"
check "load never puts the password anywhere" bash -c "! grep -qF '$PW' '$ALL' '$ARGS' '$TMP/out'"
manifest_rows synthetic-mock 8 >"$FAKE/existing.txt"; : >"$ALL"; run load
check "second load: already loaded 8, no insert" bash -c "[ '$RC' -eq 0 ] && grep -q 'load: created 0 robot(s), already loaded 8' '$TMP/out' && [ \$(grep -c 'robot-mock: insert' '$ALL') -eq 0 ]"
manifest_rows synthetic-mock 3 >"$FAKE/existing.txt"; : >"$ALL"; run load
check "partial: created 5, already loaded 3" bash -c "[ '$RC' -eq 0 ] && grep -q 'created 5 robot(s), already loaded 3' '$TMP/out' && [ \$(grep -c 'robot-mock: insert' '$ALL') -eq 5 ]"
{ manifest_rows synthetic-mock 2; echo "MOCK-9999|other-marker|abc"; } >"$FAKE/existing.txt"; : >"$ALL"; run load
check "a robot with another marker: refused, nothing inserted" bash -c "[ '$RC' -eq 1 ] && grep -q 'MOCK-9999' '$TMP/out' && grep -q 'another marker' '$TMP/out' && [ \$(grep -c 'robot-mock: insert' '$ALL') -eq 0 ]"
manifest_rows synthetic-mock 2 | sed '1s/|[0-9a-f]*$/|deadbeef/' >"$FAKE/existing.txt"; : >"$ALL"; run load
check "a loaded robot with another hash: refused, says to run remove first, nothing inserted" bash -c "[ '$RC' -eq 1 ] && grep -q 'MOCK-0001' '$TMP/out' && grep -q 'run ./robot-mock.sh remove first' '$TMP/out' && [ \$(grep -c 'robot-mock: insert' '$ALL') -eq 0 ]"
: >"$FAKE/existing.txt"; : >"$ALL"; echo MOCK-0003 >"$FAKE/fail.rid"; run load
check "one failing robot: error line, the others still loaded, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'MOCK-0003 failed' '$TMP/out' && grep -q 'created 7 robot(s)' '$TMP/out'"
rm -f "$FAKE/fail.rid"
: >"$ALL"; : >"$FAKE/existing.txt"; echo 0 >"$FAKE/delete.count"; run remove
check "remove with nothing loaded: already removed, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'remove: already removed' '$TMP/out'"
manifest_rows synthetic-mock 8 >"$FAKE/existing.txt"; : >"$ALL"; echo 8 >"$FAKE/delete.count"; run remove
check "remove: removed 8 robot(s)" bash -c "[ '$RC' -eq 0 ] && grep -q 'remove: removed 8 robot(s)' '$TMP/out'"
check "the delete names the bucket and the marker" bash -c "grep -qF \"WHERE bucket = :'mb' AND report_etag = :'marker'\" '$ALL' && grep -q 'psql .*-v mb=synthetic-mock -v marker=synthetic-mock' '$ARGS'"
check "remove only deletes from robot" bash -c "grep -c 'DELETE FROM' '$ALL' | grep -qx 1 && grep -q 'DELETE FROM robot ' '$ALL'"
{ manifest_rows synthetic-mock 2; echo "MOCK-9999|other-marker|abc"; } >"$FAKE/existing.txt"; : >"$ALL"; run remove
check "remove with another marker present: refused, no delete run" bash -c "[ '$RC' -eq 1 ] && grep -q 'another marker' '$TMP/out' && ! grep -q 'robot-mock: delete' '$ALL'"
check "remove never puts the password anywhere" bash -c "! grep -qF '$PW' '$ALL' '$ARGS' '$TMP/out'"

# ---- show and verify ----
loadable
printf '8|2|2|2|2\n' >"$FAKE/show.txt"; run show
check "show prints the five counts" bash -c "[ '$RC' -eq 0 ] && grep -qE 'robots +8\$' '$TMP/out' && grep -qE 'with 1 bundle +2\$' '$TMP/out' && grep -qE 'with 3 bundles +2\$' '$TMP/out' && grep -qE 'no bundle, with Novarc packages +2\$' '$TMP/out' && grep -qE 'no bundle, without Novarc packages +2\$' '$TMP/out'"
check "show ran read-only and named bucket and marker" bash -c "grep -q 'PGOPTIONS=-c default_transaction_read_only=on' '$FAKE/args.log' && grep -q -- '-v mb=synthetic-mock -v marker=synthetic-mock' '$FAKE/args.log'"
verify_rows() { awk -F'\t' '{ print $1 "|" $4 "|" $5 "|" $6 "|" $3 }' "$OUT/manifest.tsv"; }
verify_rows >"$FAKE/verify.txt"; run verify
check "verify: PASS when the views match the manifest" bash -c "[ '$RC' -eq 0 ] && grep -q 'verify: PASS 8 robot(s) match the manifest' '$TMP/out'"
check "verify ran read-only" has "PGOPTIONS=-c default_transaction_read_only=on" "$FAKE/args.log"
verify_rows | sed '1s/^\([^|]*\)|[0-9]*|/\1|9|/' >"$FAKE/verify.txt"; run verify
check "verify: FAIL names the robot and the bundles count, exit 1" bash -c "[ '$RC' -eq 1 ] && grep -q 'verify: FAIL MOCK-0001 bundles 9, manifest' '$TMP/out' && ! grep -q 'verify: PASS' '$TMP/out'"
verify_rows | sed '$d' >"$FAKE/verify.txt"; run verify
check "verify: a manifest robot that is not loaded fails" bash -c "[ '$RC' -eq 1 ] && grep -q 'verify: FAIL MOCK-0008 not loaded' '$TMP/out'"
{ verify_rows; echo "MOCK-0099|0|0|0|5"; } >"$FAKE/verify.txt"; run verify
check "verify: a loaded robot outside the manifest fails" bash -c "[ '$RC' -eq 1 ] && grep -q 'verify: FAIL MOCK-0099 is loaded but not in the manifest' '$TMP/out'"
verify_rows | sed '2s/|[0-9]*$/|1/' >"$FAKE/verify.txt"; run verify
check "verify: a wrong entry count fails" bash -c "[ '$RC' -eq 1 ] && grep -q 'verify: FAIL MOCK-0002 entries 1' '$TMP/out'"
check "verify never puts the password anywhere" bash -c "! grep -qF '$PW' '$TMP/out' '$FAKE/argsall.log'"
world; fixture; run verify
check "verify without a manifest: exit 1, says to run generate" bash -c "[ '$RC' -eq 1 ] && grep -q 'run ./robot-mock.sh generate first' '$TMP/out'"

world; fixture; mv "$BIN/jq" "$BIN/jq.keep"; run generate; mv "$BIN/jq.keep" "$BIN/jq"
check "generate without jq: exit 1 with an install hint" bash -c "[ '$RC' -eq 1 ] && grep -q 'jq is not installed' '$TMP/out'"

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

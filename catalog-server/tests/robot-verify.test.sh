#!/usr/bin/env bash
# Tests robot-verify.sh with a fake aws and a fake psql. Never touches AWS or a real database.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }
like() { grep -qE -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
R="$TMP/repo"; C="$R/catalog-server"; BIN="$TMP/bin"; export FAKE="$TMP/fake" HOME="$TMP/home" TMPDIR="$TMP/mk"
mkdir -p "$R/lib" "$C/lib" "$BIN" "$FAKE" "$HOME" "$TMPDIR" "$TMP/etc"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC"/{robot-verify.sh,robot-verify.conf,protected-lib.sh,database.conf,cat-ctl.conf} "$C/"
cp "$SRC"/lib/{common.sh,robot_verify.py} "$C/lib/"
PW="s3cr3t-Pw_0123456789"
printf 'CATALOG_DB_PASSWORD=%s\n' "$PW" >"$TMP/etc/DB.secrets"
sed -i "s|^SECRETS_FILE=.*|SECRETS_FILE=$TMP/etc/DB.secrets|" "$C/database.conf"
sed -i "s|^RUN_CONFIG=.*|RUN_CONFIG=$TMP/etc/sync.toml|" "$C/cat-ctl.conf"
cat >"$TMP/etc/sync.toml" <<'T'
[robot_data.one]
bucket = "bucket-one"
aws_profile = "p-one"
[robot_data.two]
bucket = "bucket-two"
aws_profile = "p-two"
T
printf '#!/bin/sh\necho "sudo $*" >>"$FAKE/sudo.log"; exit 1\n' >"$BIN/sudo"
cat >"$BIN/aws" <<'X'
#!/usr/bin/env bash
echo "$* AWS_PROFILE=${AWS_PROFILE-unset}" >>"$FAKE/aws.log"
args="$*"; bucket=""; key=""; profile=""; out=""
while [ "$#" -gt 0 ]; do case "$1" in --bucket) bucket="$2"; shift ;; --profile) profile="$2"; shift ;; --key) key="$2"; out="$3"; shift 2 ;; esac; shift; done
case "$args" in
  "sts get-caller-identity"*) [ ! -f "$FAKE/logged-out" ] || { echo "Token expired" >&2; exit 255; }; echo 1 ;;
  "sso login"*) [ -f "$FAKE/login-fails" ] || rm -f "$FAKE/logged-out" ;;
  "s3api list-objects-v2"*)
    [ ! -f "$FAKE/deny-$bucket" ] || { echo "AccessDenied" >&2; exit 254; }
    [ -d "$FAKE/s3/$bucket" ] || { echo null; exit 0; }
    ls "$FAKE/s3/$bucket" | python3 -c 'import json,sys; print(json.dumps([l.strip()+"/" for l in sys.stdin]))' ;;
  "s3api get-object"*)
    f="$FAKE/s3/$bucket/$key"
    [ ! -f "$FAKE/fail-${key%%/*}" ] || { echo "SlowDown" >&2; exit 254; }
    [ -f "$f" ] || { echo "An error occurred (NoSuchKey)" >&2; exit 254; }
    cp "$f" "$out"
    printf '{"ETag":"\\"%s\\"","LastModified":"2026-12-20T10:00:00+00:00"}\n' "$(md5sum <"$f" | cut -d' ' -f1)" ;;
  *) echo "unexpected aws call: $args" >&2; exit 99 ;;
esac
X
cat >"$BIN/psql" <<'X'
#!/usr/bin/env bash
echo "psql $* PGOPTIONS=${PGOPTIONS-}" >"$FAKE/psql.log"; stat -c %a "$PGPASSFILE" >"$FAKE/pgpass.mode"; cat >"$FAKE/sql"
[ ! -f "$FAKE/psql-fails" ] || exit 2
cat "$FAKE/db"
X
chmod +x "$BIN"/*
export PATH="$BIN:$PATH"

world() { rm -rf "${FAKE:?}"; mkdir -p "$FAKE"; : >"$FAKE/db"; : >"$FAKE/aws.log"; }
s3() { mkdir -p "$FAKE/s3/$1/$2/NovHealth"; printf '%s' "$3" >"$FAKE/s3/$1/$2/NovHealth/software_version.json"; }
db() { # bucket robot outcome entries [etag]: the etag defaults to that of the file on S3
  local etag="${5:-$(md5sum <"$FAKE/s3/$1/$2/NovHealth/software_version.json" | cut -d' ' -f1)}"
  printf '{"bucket":"%s","robot":"%s","etag":"%s","outcome":"%s","checked":"2026-12-28T10:11:00Z","entries":%s}\n' "$1" "$2" "$etag" "$3" "$4" >>"$FAKE/db"
}
run() { bash "$C/robot-verify.sh" "$@" >"$TMP/out" 2>&1; RC=$?; }
LUNA='[{"name":"luna","version":"1.5","publisher":"N","install_date":"20260101"}]'
LUNA_DB='[["luna","1.5","N","20260101"]]'

world
check "help exits 0 and names --only" bash -c "bash '$C/robot-verify.sh' --help | grep -q -- '--only KEY'"
run --bogus; check "unknown option: exit 2" test "$RC" -eq 2
run --only nope; check "unknown key: exit 2 and the known keys" test "$RC" -eq 2
check "unknown key: names the choices" has "choose from one, two" "$TMP/out"

world; s3 bucket-one R1 "$LUNA"; db bucket-one R1 ok "$LUNA_DB"
s3 bucket-one R2 '[]'; db bucket-one R2 ok '[]'
s3 bucket-two W1 ''; db bucket-two W1 malformed '[]'
mkdir -p "$FAKE/s3/bucket-one/R3"
run
check "all match: exit 0 and PASS" test "$RC" -eq 0
check "all match: the count" has "Result: PASS: 3 robots match, 0 do not, 0 bucket(s) not read, 1 programs read from S3" "$TMP/out"
check "a robot without a report is counted" like '^  one +3 +1 +2 +2 ' "$TMP/out"
check "an empty list is listed" has "one:R2  report of 2026-12-20, [] (empty list)" "$TMP/out"
check "an unreadable file known as such matches and is listed" has "two:W1  0 bytes" "$TMP/out"
check "the report is saved" has "Result: PASS" "$C/local/robot-verify/report.txt"
check "the password is not printed" hasnt "$PW" "$TMP/out"
check "the password is not on a command line" hasnt "$PW" "$FAKE/psql.log"
check "the password file is private" has 600 "$FAKE/pgpass.mode"
check "the database session is read-only" has "default_transaction_read_only=on" "$FAKE/psql.log"
check "the SQL only selects" bash -c "! grep -qiE 'insert|update|delete|create|drop' '$FAKE/sql'"
check "only reading S3 calls" bash -c "! grep -vE '^(sts get-caller-identity|s3api (list-objects-v2|get-object)) ' '$FAKE/aws.log'"
check "no sudo" test ! -e "$FAKE/sudo.log"
check "temporary files are removed" test -z "$(ls -A "$TMPDIR")"
AWS_PROFILE=other run; check "the shell's AWS settings are not used" hasnt "AWS_PROFILE=other" "$FAKE/aws.log"
: >"$FAKE/aws.log"; run --only one; check "--only reads one bucket" hasnt "bucket-two" "$FAKE/aws.log"

world; s3 bucket-one R1 '[{"name":"luna","version":"1.5"},{"name":"ghost","version":"6"}]'; db bucket-one R1 ok '[["luna","1.5",null,null],["hermit","7",null,null]]'
s3 bucket-one R2 "$LUNA"; db bucket-one R2 ok '[["luna","1.4","N","20260101"]]' oldetag
s3 bucket-one R3 "$LUNA"; db bucket-one R3 ok '[["luna","1.5","N","20250101"]]'
s3 bucket-one R4 "$LUNA"; db bucket-one R4 ok "$LUNA_DB" oldetag
s3 bucket-one R5 "$LUNA"
db bucket-one R6 ok "$LUNA_DB" oldetag
s3 bucket-one R7 "$LUNA"; db bucket-one R7 ok "$LUNA_DB"; touch "$FAKE/fail-R7"
s3 bucket-one R8 '{}'; db bucket-one R8 ok '[]'
s3 bucket-one R9 "$LUNA"; db bucket-one R9 malformed '[]'
run
check "differences: exit 1 and FAIL" test "$RC" -eq 1
check "different: only on S3" has "different  one:R1  only on S3: ghost 6" "$TMP/out"
check "different: only in the catalog" has "different  one:R1  only in the catalog: hermit 7" "$TMP/out"
check "changed after the read" has "changed  one:R2  only on S3: luna 1.5" "$TMP/out"
check "different: install date" has "different  one:R3  luna 1.5: publisher and date" "$TMP/out"
check "a new file with the same content matches" hasnt "one:R4" "$TMP/out"
check "missing from the catalog" has "missing  one:R5" "$TMP/out"
check "gone from S3" has "gone  one:R6" "$TMP/out"
check "a failed read is not a match" has "failed  one:R7  SlowDown" "$TMP/out"
check "unreadable on S3, readable in the catalog" has "different  one:R8  the file cannot be read" "$TMP/out"
check "readable on S3, unreadable in the catalog" has "different  one:R9  the file can be read" "$TMP/out"
check "the result counts them" has "Result: FAIL: 1 robots match, 8 do not" "$TMP/out"

world; s3 bucket-one R1 '[{"name":" ","version":"1"},{"name":"a"},7,{"name":"b","version":"2","publisher":5,"install_date":true},{"name":"b","version":"2"},{"name":"novarc-bundle-mig-8","version":"8.0.3"},{"name":"novarc-bundle-manager","version":"1"}]'
db bucket-one R1 ok '[["b","2",null,null],["novarc-bundle-mig-8","8.0.3",null,null],["novarc-bundle-manager","1",null,null]]'
s3 bucket-one R2 '[{"name":"x","version":""}]'; db bucket-one R2 ok '[]'
run
check "left-out programs do not break the match" test "$RC" -eq 0
check "left-out programs are counted" has "leaves out (4)" "$TMP/out"
check "left out: no name" has "one:R1  no name" "$TMP/out"
check "left out: no version" has "one:R1  no version" "$TMP/out"
check "left out: not an object" has "one:R1  not an object: 7" "$TMP/out"
check "an empty robot with unusable programs says so" has "one:R2  report of 2026-12-20, 1 unusable program(s)" "$TMP/out"
check "bundles are listed without the manager" like '^  one:R1  novarc-bundle-mig-8 8\.0\.3$' "$TMP/out"

world; s3 bucket-one R1 "$LUNA"; db bucket-one R1 ok "$LUNA_DB"; touch "$FAKE/deny-bucket-two"; run
check "a bucket that cannot be listed: exit 1" test "$RC" -eq 1
check "a bucket that cannot be listed is named" has "two: the bucket cannot be listed: AccessDenied" "$TMP/out"
world; run; check "nothing to compare is not a PASS" test "$RC" -eq 1
world; touch "$FAKE/psql-fails"; run; check "database failure: exit 1, S3 not read" bash -c "test $RC -eq 1 && ! grep -q s3api '$FAKE/aws.log'"
world; s3 bucket-one R1 "$LUNA"; db bucket-one R1 ok "$LUNA_DB"; touch "$FAKE/logged-out"; run
check "logged out: logs in, then compares" test "$RC" -eq 0
check "logged out: one login for both profiles" test "$(grep -c '^sso login' "$FAKE/aws.log")" -eq 1
world; touch "$FAKE/logged-out" "$FAKE/login-fails"; run; check "failed login: exit 1" test "$RC" -eq 1

echo "---"; echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

#!/usr/bin/env bash
# Tests setup-database.sh with fake psql, sudo and pg_isready on a private PATH. Never touches a real database.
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
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE" "$HOME" "$TMP/ext" "$TMP/mk"
export TMPDIR="$TMP/mk"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/setup-database.sh" "$SRC/database.conf" "$SRC/scram-verifier.py" "$R/catalog-server/"
S="$R/catalog-server/setup-database.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp chmod mv stat python3 basename; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
fake() { cat >"$BIN/$1"; chmod +x "$BIN/$1"; }
fake sudo <<'X'
#!/bin/sh
echo "sudo $*" >>"$FAKE/calls.log"; shift 2; exec "$@"
X
fake pg_isready <<'X'
#!/bin/sh
[ -f "$FAKE/pg_up" ]
X
fake psql <<'X'
#!/bin/bash
echo "psql $*" >>"$FAKE/calls.log"
sql=""; user=""; a=("$@"); i=0
while [ "$i" -lt "${#a[@]}" ]; do
  case "${a[$i]}" in -c|-tAc) sql="${a[$((i+1))]}"; i=$((i+1)) ;; -U) user="${a[$((i+1))]}"; i=$((i+1)) ;; esac
  i=$((i+1))
done
[ -n "$sql" ] || { sql="$(cat)"; echo "$sql" >>"$FAKE/stdin.log"; }
case "$sql" in
  *pg_roles*) [ -f "$FAKE/role" ] && echo 1 ;;
  *pg_database*) [ -f "$FAKE/db" ] && echo 1 ;;
  "CREATE ROLE"*|"ALTER ROLE"*) printf '%s' "$sql" | sed "s/.*PASSWORD '\(.*\)';.*/\1/" >"$FAKE/role" ;;
  "CREATE DATABASE"*) touch "$FAKE/db" ;;
  REVOKE*) ;;
  "SELECT 1")
    [ -n "$user" ] && [ -f "$FAKE/role" ] && [ -f "$FAKE/db" ] || exit 2
    pw="$(cut -d: -f5- "$PGPASSFILE")"
    PW="$pw" V="$(cat "$FAKE/role")" python3 -I - <<'P' || { echo "password authentication failed" >&2; exit 2; }
import base64, hashlib, hmac, os, sys
_, rest = os.environ["V"].split("$", 1)
it, salt = rest.split("$")[0].split(":")
stored = rest.split("$")[1].split(":")[0]
sp = hashlib.pbkdf2_hmac("sha256", os.environ["PW"].encode(), base64.b64decode(salt), int(it))
ck = hmac.new(sp, b"Client Key", hashlib.sha256).digest()
sys.exit(0 if base64.b64encode(hashlib.sha256(ck).digest()).decode() == stored else 1)
P
    echo 1 ;;
esac
X
export PATH="$BIN"
SECRETS="$R/novhub-local-stack/.state/secrets/catalog/DB.secrets"
ENVF="$TMP/ext/.env"
run() { bash "$S" --env-file "$ENVF" "$@" >"$TMP/out" 2>&1; RC=$?; }
world() { rm -rf "$R/novhub-local-stack" "$FAKE/role" "$FAKE/db" "$FAKE/calls.log" "$FAKE/stdin.log"; touch "$FAKE/pg_up"; printf 'OTHER=1\nCATALOG_SYNC_DATABASE__URL=\nLAST=2\n' >"$ENVF"; chmod 644 "$ENVF"; }

check "verifier matches the RFC 7677 SCRAM test vector" bash -c "
  v=\$(printf 'pencil\n' | python3 -I '$R/catalog-server/scram-verifier.py' verifier 4096 --salt-b64 W22ZaJ0SNY7soEsUEjb6gQ==)
  [ \"\$v\" = 'SCRAM-SHA-256\$4096:W22ZaJ0SNY7soEsUEjb6gQ==\$WG5d8oPm3OtcPnkdi4Uo7BkeZkBFzpcXkuLmtbsT4qY=:wfPLwcE6nTWhTAmQ7tl2KeoiWGPlZqQxSrmfPwDl2dU=' ]"

world; run --check
check "check on empty: exit 1" test "$RC" -eq 1
check "check on empty: nothing created" bash -c "! test -e '$SECRETS' && ! test -e '$FAKE/role' && ! test -e '$FAKE/db'"
check "check on empty: no CREATE call" bash -c "! grep -q CREATE '$FAKE/stdin.log' 2>/dev/null"

world; run
check "fresh: exit 0" test "$RC" -eq 0
check "fresh: secrets created" has "secrets file: created" "$TMP/out"
check "fresh: role created" has "role catalog: created" "$TMP/out"
check "fresh: database created" has "database catalog: created (owner catalog)" "$TMP/out"
check "fresh: login verified" has "verified" "$TMP/out"
check "fresh: env file created" has "env file: created CATALOG_SYNC_DATABASE__URL" "$TMP/out"
check "secrets file mode 600" test "$(stat -c %a "$SECRETS")" = 600
check "secrets dir mode 700" test "$(stat -c %a "$(dirname "$SECRETS")")" = 700
PW="$(grep '^CATALOG_DB_PASSWORD=' "$SECRETS" | cut -d= -f2-)"
check "password has 64 hex chars" bash -c "[[ '$PW' =~ ^[0-9a-f]{64}\$ ]]"
check "password not on screen" hasnt "$PW" "$TMP/out"
check "password not in any command line" hasnt "$PW" "$FAKE/calls.log"
check "password not in SQL text" hasnt "$PW" "$FAKE/stdin.log"
check "SQL carries a SCRAM verifier" has "PASSWORD 'SCRAM-SHA-256\$4096:" "$FAKE/stdin.log"
check "role has no extra rights" has "NOSUPERUSER NOCREATEDB NOCREATEROLE" "$FAKE/stdin.log"
check "psql for admin runs as the postgres user" has "sudo -u postgres psql" "$FAKE/calls.log"
check "env file: url written with the password" has "CATALOG_SYNC_DATABASE__URL=postgres://catalog:$PW@127.0.0.1:5432/catalog" "$ENVF"
check "env file: other lines kept in place" bash -c "[ \"\$(sed -n 1p '$ENVF')\" = OTHER=1 ] && [ \"\$(sed -n 3p '$ENVF')\" = LAST=2 ]"
check "env file mode 600" test "$(stat -c %a "$ENVF")" = 600
check "no temporary file left behind" bash -c "shopt -s nullglob dotglob; f=('$TMP/mk'/*); [ \${#f[@]} -eq 0 ]"

: >"$FAKE/calls.log"; : >"$FAKE/stdin.log"; run
check "second run: exit 0" test "$RC" -eq 0
check "second run: already everywhere" bash -c "test \$(grep -c 'already' '$TMP/out') -ge 4"
check "second run: nothing created" hasnt "created" "$TMP/out"
check "second run: no CREATE or ALTER" bash -c "! grep -qE 'CREATE|ALTER' '$FAKE/stdin.log'"
check "second run: password unchanged" has "CATALOG_DB_PASSWORD=$PW" "$SECRETS"

run --reset-password
check "reset: exit 0" test "$RC" -eq 0
check "reset: role password reset" has "role catalog: password reset" "$TMP/out"
NEW="$(grep '^CATALOG_DB_PASSWORD=' "$SECRETS" | cut -d= -f2-)"
check "reset: password changed" test "$NEW" != "$PW"
check "reset: login verified with the new password" has "verified" "$TMP/out"
check "reset: env file holds the new password" has "$NEW@127.0.0.1" "$ENVF"
check "reset: new password not on screen" hasnt "$NEW" "$TMP/out"

world; echo x >"$FAKE/role"
run
check "role exists without stored password: exit 1" test "$RC" -eq 1
check "role exists without stored password: hint" has "run with --reset-password" "$TMP/out"
check "role exists without stored password: no secrets file written" bash -c "! test -e '$SECRETS'"

world; run; echo "CATALOG_DB_PASSWORD=wrong" >"$SECRETS"; chmod 600 "$SECRETS"
run
check "stored password does not match: exit 1" test "$RC" -eq 1
check "stored password does not match: hint" has "the stored password does not match the role" "$TMP/out"

chmod 644 "$SECRETS"; run
check "loose secrets file mode refused" has "is mode 644, not 0600 - refusing" "$TMP/out"

world; rm -f "$FAKE/pg_up"; run
check "postgres down: exit 1" test "$RC" -eq 1
check "postgres down: reason" has "is not reachable" "$TMP/out"

world; rm -f "$ENVF"; run
check "env file missing: still exit 0" test "$RC" -eq 0
check "env file missing, no example: skipped notice" has "no $ENVF.example next to it, skipped" "$TMP/out"
check "env file is not created" bash -c "! test -e '$ENVF'"

world; rm -f "$ENVF"; printf 'FROM_EXAMPLE=1\nCATALOG_SYNC_DATABASE__URL=\n' >"$ENVF.example"; run
check "env file missing, example present: created from it" has "env file: created from $ENVF.example" "$TMP/out"
check "env file from example: keeps its lines" has "FROM_EXAMPLE=1" "$ENVF"
check "env file from example: url set" has "CATALOG_SYNC_DATABASE__URL=postgres://catalog:" "$ENVF"
check "env file from example: mode 600" test "$(stat -c %a "$ENVF")" = 600
rm -f "$ENVF.example"

world; printf 'A=1' >"$ENVF"; run
check "env file without the key: appended" has "CATALOG_SYNC_DATABASE__URL=postgres://" "$ENVF"
check "env file without trailing newline: A kept" has "A=1" "$ENVF"

run --bogus
check "unknown option: exit 2" test "$RC" -eq 2
run --check --reset-password
check "check with reset refused" test "$RC" -eq 2
run --help
check "help: exit 0" test "$RC" -eq 0
check "help says the password stays off the command line" has "never put on a command line" "$TMP/out"

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]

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
ETC="$TMP/etc/catalog"
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE/meta" "$HOME" "$TMP/ext" "$TMP/mk"
export TMPDIR="$TMP/mk"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/setup-database.sh" "$SRC/database.conf" "$SRC/scram-verifier.py" "$SRC/protected-lib.sh" "$R/catalog-server/"
sed -i "s|^LEGACY_CONF_DIR=.*|LEGACY_CONF_DIR=$TMP/etc/legacy|; s|^CONF_DIR=.*|CONF_DIR=$ETC|; s|^SECRETS_FILE=.*|SECRETS_FILE=$ETC/DB.secrets|; s|^ENV_FILE=.*|ENV_FILE=$ETC/catalog.env|" "$R/catalog-server/database.conf"
S="$R/catalog-server/setup-database.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date touch cp chmod mv stat python3 basename ln test; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
fake() { cat >"$BIN/$1"; chmod +x "$BIN/$1"; }
fake sudo <<'X'
#!/bin/bash
echo "sudo $*" >>"$FAKE/calls.log"
meta() { printf '%s' "$FAKE/meta/$(printf '%s' "$1" | tr / _)"; }
setmeta() { printf '%s %s:%s\n' "$3" "$4" "$5" >"$(meta "$1")"; }
if [ "$1" = -u ]; then shift 2; exec "$@"; fi
cmd="$1"; shift
case "$cmd" in
  groupadd) touch "$FAKE/group" ;;
  install)
    dir=0; o=root; g=root; m=755; args=()
    while [ "$#" -gt 0 ]; do case "$1" in -d) dir=1; shift ;; -o) o="$2"; shift 2 ;; -g) g="$2"; shift 2 ;; -m) m="$2"; shift 2 ;; *) args+=("$1"); shift ;; esac; done
    if [ "$dir" -eq 1 ]; then mkdir -p "${args[0]}"; else cp "${args[0]}" "${args[1]}"; fi
    d="${args[${#args[@]}-1]}"; chmod 700 "$d"; printf '%s %s:%s\n' "$m" "$o" "$g" >"$(meta "$d")" ;;
  stat) f="${@: -1}"; if [ -f "$(meta "$f")" ]; then cat "$(meta "$f")"; else echo "$(stat -c '%a' "$f") $USER:$USER"; fi ;;
  chown) read -r m _ <"$(meta "$2")" 2>/dev/null; printf '%s %s\n' "${m:-644}" "$1" >"$(meta "$2")" ;;
  chmod) read -r _ og <"$(meta "$2")" 2>/dev/null; printf '%s %s\n' "$1" "${og:-root:root}" >"$(meta "$2")" ;;
  *) exec "$cmd" "$@" ;;
esac
X
fake getent <<'X'
#!/bin/sh
[ "$1" = group ] && [ -f "$FAKE/group" ]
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
  *pg_database*) n="${sql#*datname=\'}"; n="${n%%\'*}"; [ -f "$FAKE/dbs/$n" ] && echo 1 ;;
  "CREATE ROLE"*|"ALTER ROLE"*) printf '%s' "$sql" | sed "s/.*PASSWORD '\(.*\)';.*/\1/" >"$FAKE/role" ;;
  "CREATE DATABASE"*) n="${sql#CREATE DATABASE }"; n="${n%% *}"; touch "$FAKE/dbs/$n" ;;
  REVOKE*) ;;
  "SELECT 1")
    [ -n "$user" ] && [ -f "$FAKE/role" ] && [ -f "$FAKE/dbs/catalog" ] || exit 2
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
SECRETS="$ETC/DB.secrets"
ENVF="$ETC/catalog.env"
metaof() { cat "$FAKE/meta/$(printf '%s' "$1" | tr / _)"; }
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }
world() {
  rm -rf "${TMP:?}/etc" "${R:?}/novhub-local-stack" "${FAKE:?}"/* ; mkdir -p "$FAKE/meta" "$FAKE/dbs"
  touch "$FAKE/pg_up" "$FAKE/group"
  mkdir -p "$ETC"; printf '750 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC" | tr / _)"
}
world_env() { printf 'OTHER=1\nCATALOG_SYNC_DATABASE__URL=\nLAST=2\n' >"$ENVF"; printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ENVF" | tr / _)"; }

check "verifier matches the RFC 7677 SCRAM test vector" bash -c "
  v=\$(printf 'pencil\n' | python3 -I '$R/catalog-server/scram-verifier.py' verifier 4096 --salt-b64 W22ZaJ0SNY7soEsUEjb6gQ==)
  [ \"\$v\" = 'SCRAM-SHA-256\$4096:W22ZaJ0SNY7soEsUEjb6gQ==\$WG5d8oPm3OtcPnkdi4Uo7BkeZkBFzpcXkuLmtbsT4qY=:wfPLwcE6nTWhTAmQ7tl2KeoiWGPlZqQxSrmfPwDl2dU=' ]"

world0() { world; rm -rf "${ETC:?}" "$FAKE/group"; }
mode_of() { metaof "$1"; }

world0; run --check
check "check on empty: exit 1" test "$RC" -eq 1
check "check on empty: nothing created" bash -c "! test -e '$SECRETS' && ! test -e '$FAKE/role' && ! test -e '$FAKE/dbs/catalog' && ! test -e '$FAKE/group' && ! test -e '$ETC'"
check "check on empty: no CREATE call" bash -c "! grep -q CREATE '$FAKE/stdin.log' 2>/dev/null"
check "check on empty: group and directory reported missing" bash -c "grep -q 'group novarc: missing' '$TMP/out' && grep -q 'missing' '$TMP/out'"
check "check on empty: no sudo write call" bash -c "! grep -qE 'sudo (groupadd|install)' '$FAKE/calls.log'"

world0; run
check "fresh: exit 0" test "$RC" -eq 0
check "fresh: group created with --system" bash -c "grep -q 'sudo groupadd --system novarc' '$FAKE/calls.log' && grep -q 'group novarc: created' '$TMP/out'"
check "fresh: directory created root:novarc 750" bash -c "grep -q 'created (root:novarc, mode 750)' '$TMP/out' && [ \"\$(cat '$FAKE/meta/'\$(printf %s '$ETC' | tr / _))\" = '750 root:novarc' ]"
check "fresh: group and directory come before the secrets file" bash -c "grep -n 'groupadd\|install -d\|install -o' '$FAKE/calls.log' | head -3 | cut -d: -f2 | cut -c1-40 | head -1 | grep -q groupadd"
check "fresh: secrets created" has "secrets file: created" "$TMP/out"
check "fresh: role created" has "role catalog: created" "$TMP/out"
check "fresh: database created" has "database catalog: created (owner catalog)" "$TMP/out"
check "fresh: test database created" has "database catalog_test: created (owner catalog)" "$TMP/out"
check "fresh: public access revoked on both databases" bash -c "[ \$(grep -c '^psql.*REVOKE CONNECT ON DATABASE' '$FAKE/calls.log') -eq 2 ]"
check "fresh: login verified" has "verified" "$TMP/out"
check "fresh: env file created" has "env file: created CATALOG_SYNC_DATABASE__URL" "$TMP/out"
check "secrets file installed root:novarc 640 through sudo" bash -c "grep -q 'sudo install -o root -g novarc -m 640' '$FAKE/calls.log' && [ \"\$(cat '$FAKE/meta/'\$(printf %s '$SECRETS' | tr / _))\" = '640 root:novarc' ]"
check "env file installed root:novarc 640" bash -c "[ \"\$(cat '$FAKE/meta/'\$(printf %s '$ENVF' | tr / _))\" = '640 root:novarc' ]"
PW="$(grep '^CATALOG_DB_PASSWORD=' "$SECRETS" | cut -d= -f2-)"
check "password has 64 hex chars" bash -c "[[ '$PW' =~ ^[0-9a-f]{64}\$ ]]"
check "password not on screen" hasnt "$PW" "$TMP/out"
check "password not in any command line" hasnt "$PW" "$FAKE/calls.log"
check "password not in SQL text" hasnt "$PW" "$FAKE/stdin.log"
check "SQL carries a SCRAM verifier" has "PASSWORD 'SCRAM-SHA-256\$4096:" "$FAKE/stdin.log"
check "role has no extra rights" has "NOSUPERUSER NOCREATEDB NOCREATEROLE" "$FAKE/stdin.log"
check "psql for admin runs as the postgres user" has "sudo -u postgres psql" "$FAKE/calls.log"
check "env file: url written with the password" has "CATALOG_SYNC_DATABASE__URL=postgres://catalog:$PW@127.0.0.1:5432/catalog" "$ENVF"
check "no temporary file left behind" bash -c "shopt -s nullglob dotglob; f=('$TMP/mk'/*); [ \${#f[@]} -eq 0 ]"

: >"$FAKE/calls.log"; : >"$FAKE/stdin.log"; run
check "second run: exit 0" test "$RC" -eq 0
check "second run: already everywhere" bash -c "test \$(grep -c 'already' '$TMP/out') -ge 6"
check "second run: nothing created" hasnt "created" "$TMP/out"
check "second run: no group or file write" bash -c "! grep -qE 'sudo (groupadd|install|chown|chmod)' '$FAKE/calls.log'"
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

world; world_env; run
check "existing env file: other lines kept in place" bash -c "[ \"\$(sed -n 1p '$ENVF')\" = OTHER=1 ] && [ \"\$(sed -n 3p '$ENVF')\" = LAST=2 ]"
check "existing env file: url set on its own line" has "CATALOG_SYNC_DATABASE__URL=postgres://catalog:" "$ENVF"
world; printf 'A=1' >"$ENVF"; printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ENVF" | tr / _)"; run
check "env file without the key: appended, A kept" bash -c "grep -q 'CATALOG_SYNC_DATABASE__URL=postgres://' '$ENVF' && grep -q '^A=1' '$ENVF'"

LEG="$R/novhub-local-stack/.state/secrets/catalog/DB.secrets"
mkverifier() { printf '%s\n' "$1" | python3 -I "$R/catalog-server/scram-verifier.py" verifier 4096 >"$FAKE/role"; }
mklegacy() { mkdir -p "$(dirname "$LEG")"; printf 'CATALOG_DB_PASSWORD=%s\n' "$1" >"$LEG"; chmod 600 "$LEG"; }

world; touch "$FAKE/dbs/catalog"; mkverifier legacy-pw-0123; mklegacy legacy-pw-0123; run
check "earlier secrets file with a working password: reused, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'created from the earlier file' '$TMP/out' && grep -q 'password verified' '$TMP/out'"
check "earlier password: new secrets file holds it, root:novarc 640" bash -c "grep -qx 'CATALOG_DB_PASSWORD=legacy-pw-0123' '$SECRETS' && [ \"\$(cat '$FAKE/meta/'\$(printf %s '$SECRETS' | tr / _))\" = '640 root:novarc' ]"
check "earlier password: the role password was not changed" bash -c "! grep -q 'ALTER ROLE' '$FAKE/stdin.log' 2>/dev/null"
check "earlier password: never printed or on a command line or in SQL" bash -c "! grep -q 'legacy-pw-0123' '$TMP/out' '$FAKE/calls.log' '$FAKE/stdin.log' 2>/dev/null"
check "earlier password: env file carries it" has "catalog:legacy-pw-0123@127.0.0.1" "$ENVF"
check "earlier file is left in place" test -f "$LEG"
check "earlier password: no temporary files left" bash -c "shopt -s nullglob dotglob; f=('$TMP/mk'/*); [ \${#f[@]} -eq 0 ]"
run
check "then: second run is all already" bash -c "[ '$RC' -eq 0 ] && ! grep -q 'created' '$TMP/out'"

world; touch "$FAKE/dbs/catalog"; mkverifier the-real-password; mklegacy not-the-password; run
check "earlier password that does not work: warned, role password reset automatically, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'its password does not work' '$TMP/out' && grep -q 'reset automatically' '$TMP/out' && grep -q 'ALTER ROLE catalog PASSWORD' '$FAKE/stdin.log' && grep -q 'role catalog: password reset' '$TMP/out'"
check "auto reset: new password is neither old one, login verified" bash -c "! grep -qE 'not-the-password|the-real-password' '$SECRETS' && grep -q 'verified' '$TMP/out'"
check "auto reset: no password on screen" bash -c "! grep -qE 'not-the-password|the-real-password|\$(grep CATALOG_DB_PASSWORD '$SECRETS' | cut -d= -f2)' '$TMP/out'"

world; touch "$FAKE/dbs/catalog"; mkverifier old; run
check "role exists, no earlier file: reset automatically, exit 0, says so" bash -c "[ '$RC' -eq 0 ] && grep -q 'reset automatically' '$TMP/out' && test -f '$SECRETS' && grep -q 'verified' '$TMP/out'"
world; touch "$FAKE/dbs/catalog"; mkverifier legacy-pw-0123; mkdir -p "$TMP/elsewhere"; printf 'CATALOG_DB_PASSWORD=legacy-pw-0123\n' >"$TMP/elsewhere/DB.secrets"; mkdir -p "$(dirname "$LEG")"; ln -s "$TMP/elsewhere/DB.secrets" "$LEG"; run
check "earlier file that is a symbolic link: not used, role reset" bash -c "[ '$RC' -eq 0 ] && grep -q 'reset automatically' '$TMP/out' && ! grep -qx 'CATALOG_DB_PASSWORD=legacy-pw-0123' '$SECRETS'"
world; touch "$FAKE/dbs/catalog"; mkverifier legacy-pw-0123; mklegacy legacy-pw-0123; run --check
check "check with an earlier file: changes nothing, exit 1" bash -c "[ '$RC' -eq 1 ] && ! test -e '$SECRETS' && ! grep -qE 'ALTER|CREATE' '$FAKE/stdin.log' 2>/dev/null"

world; run; echo "CATALOG_DB_PASSWORD=wrong" >"$SECRETS"; run
check "stored password does not match: exit 1" test "$RC" -eq 1
check "stored password does not match: hint" has "the stored password does not match the role" "$TMP/out"

world; run; printf '644 root:root\n' >"$FAKE/meta/$(printf '%s' "$SECRETS" | tr / _)"; run --check
check "check: loose secrets mode reported" has "is 644 root:root, expected 640 root:novarc" "$TMP/out"
run
check "run: loose secrets mode corrected through sudo" bash -c "grep -q 'sudo chown root:novarc $SECRETS' '$FAKE/calls.log' && grep -q 'sudo chmod 640 $SECRETS' '$FAKE/calls.log' && [ \"\$(cat '$FAKE/meta/'\$(printf %s '$SECRETS' | tr / _))\" = '640 root:novarc' ]"

world; printf '755 root:wheel\n' >"$FAKE/meta/$(printf '%s' "$ETC" | tr / _)"; run
check "wrong directory mode and group: corrected" bash -c "grep -q 'sudo chown root:novarc $ETC' '$FAKE/calls.log' && grep -q 'was 755 root:wheel' '$TMP/out'"
world; printf '750 alice:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC" | tr / _)"; run
check "directory not owned by root: refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'not owned by root' '$TMP/out' && ! grep -q 'sudo chown' '$FAKE/calls.log'"
world; rm -rf "${ETC:?}"; mkdir -p "$TMP/etc/real"; ln -s "$TMP/etc/real" "$ETC"; run
check "directory that is a symbolic link: refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'symbolic link' '$TMP/out'"
rm -f "$ETC"

world; rm -f "$FAKE/pg_up"; run
check "postgres down: exit 1" test "$RC" -eq 1
check "postgres down: reason" has "is not reachable" "$TMP/out"
check "postgres down: no group or directory created" bash -c "! grep -q 'sudo groupadd' '$FAKE/calls.log'"

world; touch "$FAKE/dbs/catalog"; run
check "database exists without the test database: only the test one created" bash -c "grep -q 'database catalog: already exists' '$TMP/out' && grep -q 'database catalog_test: created' '$TMP/out'"
cp "$SRC/database.conf" "$TMP/conf.keep"; sed -i 's/^DB_TEST_NAME=.*/DB_TEST_NAME=/' "$R/catalog-server/database.conf"; sed -i "s|^CONF_DIR=.*|CONF_DIR=$ETC|; s|^SECRETS_FILE=.*|SECRETS_FILE=$ETC/DB.secrets|; s|^ENV_FILE=.*|ENV_FILE=$ETC/catalog.env|" "$R/catalog-server/database.conf"
world; run
check "no DB_TEST_NAME: only one database" bash -c "! grep -q catalog_test '$TMP/out' && grep -q 'databases catalog are ready' '$TMP/out'"
sed -i 's/^DB_TEST_NAME=.*/DB_TEST_NAME=catalog/' "$R/catalog-server/database.conf"; world; run
check "DB_TEST_NAME equal to DB_NAME: refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'different from DB_NAME' '$TMP/out'"
sed -i 's/^DB_TEST_NAME=.*/DB_TEST_NAME=catalog_test/' "$R/catalog-server/database.conf"
sed -i "s|^SECRETS_FILE=.*|SECRETS_FILE=$TMP/elsewhere/DB.secrets|" "$R/catalog-server/database.conf"; world; run
check "SECRETS_FILE outside CONF_DIR: refused" bash -c "[ '$RC' -eq 1 ] && grep -q 'directly in CONF_DIR' '$TMP/out'"
sed -i "s|^SECRETS_FILE=.*|SECRETS_FILE=$ETC/DB.secrets|" "$R/catalog-server/database.conf"

world0; rm -rf "${TMP:?}/etc"; run
check "parent of the directory missing: created root:root 755, exit 0" bash -c "[ '$RC' -eq 0 ] && grep -q 'sudo install -d -o root -g root -m 755 $TMP/etc\$' '$FAKE/calls.log' && grep -q '$TMP/etc: created (root:root, mode 755)' '$TMP/out'"
run
check "parent present: left as it is, never installed over or changed" bash -c "grep -q 'etc: already exists (left as it is)' '$TMP/out' && ! grep -E 'sudo (chown|chmod) .*$TMP/etc\$' '$FAKE/calls.log'"
world; mkdir -p "$TMP/etc/legacy"; echo keep >"$TMP/etc/legacy/old.env"; run
check "legacy directory present: reported, untouched, run still succeeds" bash -c "[ '$RC' -eq 0 ] && grep -q 'earlier layout; it is not used and not touched' '$TMP/out' && [ \"\$(cat '$TMP/etc/legacy/old.env')\" = keep ] && ! grep -q 'legacy' '$FAKE/calls.log'"
world; run
check "no legacy directory: no warning" hasnt "earlier layout" "$TMP/out"

run --bogus
check "unknown option: exit 2" test "$RC" -eq 2
run --check --reset-password
check "check with reset refused" test "$RC" -eq 2
run --help
check "help: exit 0" test "$RC" -eq 0
check "help says the password stays off the command line" has "never put on a command line" "$TMP/out"

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]

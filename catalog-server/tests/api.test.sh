#!/usr/bin/env bash
# Tests the catalog read API scripts (api-keys, api-token, api-setup, setup-api-role, api-client, api-run, api-install) with real openssl and fake
# sudo, psql, pg_isready, getent, curl and server binary on a private PATH. Never touches a real database, server or /etc.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; export BIN FAKE HOME="$TMP/home" TMP
R="$TMP/repo"; ETC="$TMP/etc/catalog"; CR="$TMP/crepo"; ST="$HOME/.config/novarc-catalog-api"
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE/meta" "$HOME" "$TMP/mk" "$CR/config"
export TMPDIR="$TMP/mk"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC"/{api-lib.sh,api-keys.sh,api-token.sh,api-setup.sh,api-client.sh,api-run.sh,api-install.sh,setup-api-role.sh,api.conf,database.conf,cat-ctl.conf,protected-lib.sh,scram-verifier.py} "$R/catalog-server/"
D="$R/catalog-server"
sed -i "s|^CONF_DIR=.*|CONF_DIR=$ETC|; s|^SECRETS_FILE=.*|SECRETS_FILE=$ETC/DB.secrets|; s|^ENV_FILE=.*|ENV_FILE=$ETC/catalog.env|" "$D/database.conf"
sed -i "s|^API_SECRETS_FILE=.*|API_SECRETS_FILE=$ETC/API-DB.secrets|; s|^API_BIND=.*|API_BIND=127.0.0.1:1|; s|^API_INSTALL_BINARY=.*|API_INSTALL_BINARY=$TMP/opt/catalog-server|" "$D/api.conf"
sed -i "s|^CATALOG_REPO=.*|CATALOG_REPO=$CR|; s|^NOVARC_HOME=.*|NOVARC_HOME=$TMP/nhome|; s|^RUN_PATH=.*|RUN_PATH=$BIN|" "$D/cat-ctl.conf"
printf '[robot_data.novai-test]\nbucket = "novarc-data-us-west-2-novai-test"\naws_profile = "novai-test"\n' >"$CR/config/catalog-sync.toml"
for t in bash sh env id grep sed awk sort head tail tr cut printf cat dirname readlink mkdir rm mktemp date touch cp chmod mv stat basename ls wc install diff cmp openssl python3 test sleep base64 tee sha256sum find; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
ln -sf /usr/bin/test "$BIN/test"
fake() { cat >"$BIN/$1"; chmod +x "$BIN/$1"; }
fake sudo <<'X'
#!/bin/bash
echo "sudo $*" >>"$FAKE/calls.log"
meta() { printf '%s' "$FAKE/meta/$(printf '%s' "$1" | tr / _)"; }
if [ "$1" = -u ]; then shift 2; exec "$@"; fi
cmd="$1"; shift
case "$cmd" in
  install)
    o=root; g=root; m=755; args=()
    while [ "$#" -gt 0 ]; do case "$1" in -o) o="$2"; shift 2 ;; -g) g="$2"; shift 2 ;; -m) m="$2"; shift 2 ;; -D) shift ;; *) args+=("$1"); shift ;; esac; done
    mkdir -p "$(dirname "${args[1]}")"; cp "${args[0]}" "${args[1]}"; chmod "$m" "${args[1]}"; printf '%s %s:%s\n' "$m" "$o" "$g" >"$(meta "${args[1]}")" ;;
  stat) f="${@: -1}"; if [ -f "$(meta "$f")" ]; then cat "$(meta "$f")"; else echo "$(stat -c '%a' "$f") $USER:$USER"; fi ;;
  chown) read -r m _ <"$(meta "$2")" 2>/dev/null; printf '%s %s\n' "${m:-644}" "$1" >"$(meta "$2")" ;;
  chmod) read -r _ og <"$(meta "$2")" 2>/dev/null; printf '%s %s\n' "$1" "${og:-root:root}" >"$(meta "$2")" ;;
  *) exec "$cmd" "$@" ;;
esac
X
fake getent <<'X'
#!/bin/sh
[ "$1" = passwd ] && [ -f "$FAKE/novarc_user" ] && [ "$2" = novarc ]
X
fake pg_isready <<'X'
#!/bin/sh
[ -f "$FAKE/pg_up" ]
X
fake psql <<'X'
#!/bin/bash
echo "psql $*" >>"$FAKE/calls.log"
sql=""; user=""; db=""; a=("$@"); i=0
while [ "$i" -lt "${#a[@]}" ]; do
  case "${a[$i]}" in -c) sql="${a[$((i+1))]}"; i=$((i+1)) ;; -U) user="${a[$((i+1))]}"; i=$((i+1)) ;; -d) db="${a[$((i+1))]}"; i=$((i+1)) ;; esac
  i=$((i+1))
done
[ -n "$sql" ] || { sql="$(cat)"; printf '%s\n' "$sql" >>"$FAKE/stdin.log"; }
if [ -n "$user" ]; then
  [ -s "$PGPASSFILE" ] && [ "$(stat -c %a "$PGPASSFILE")" = 600 ] || { echo "no password file" >&2; exit 2; }
  cp "$PGPASSFILE" "$FAKE/pgpass.seen"
  case "$sql" in
    "SELECT 1;"*) echo 1 ;;
    *"SELECT 1 FROM "*) t="${sql#*SELECT 1 FROM }"; t="${t%% *}"; t="${t%%;*}"
        grep -qx "$t:SELECT" "$FAKE/grants_$db" 2>/dev/null || { echo "ERROR:  permission denied for table $t"; exit 3; } ;;
    *"INSERT INTO"*|*"UPDATE "*|*"DELETE FROM"*|*TRUNCATE*) [ -f "$FAKE/writable" ] || { echo "ERROR:  permission denied for table x"; exit 3; } ;;
    *"CREATE TABLE"*) [ -f "$FAKE/create_ok" ] || { echo "ERROR:  permission denied for schema public"; exit 3; } ;;
  esac
  exit 0
fi
case "$sql" in
  *pg_roles*) [ -f "$FAKE/role" ] && echo 1 ;;
  *pg_database*) n="${sql#*datname=\'}"; n="${n%%\'*}"; [ -f "$FAKE/dbs/$n" ] && echo 1 ;;
  "CREATE ROLE"*|"ALTER ROLE"*) printf '%s' "$sql" >"$FAKE/role" ;;
  "SELECT has_database_privilege"*) n="${sql#*, \'}"; n="${n%%\'*}"; [ -f "$FAKE/connect_$n" ] && echo t || echo f ;;
  "GRANT CONNECT ON DATABASE "*) n="${sql#GRANT CONNECT ON DATABASE }"; n="${n%% *}"; touch "$FAKE/connect_$n" ;;
  *to_regclass*) [ -f "$FAKE/missing_$db" ] && echo f || echo t ;;
  "SELECT 1") echo 1 ;;
  *has_table_privilege*) cat "$FAKE/grants_$db" 2>/dev/null ;;
  *"GRANT SELECT ON"*)
    l="$(grep '^GRANT SELECT ON' <<<"$sql")"; l="${l#GRANT SELECT ON }"; l="${l%% TO *}"
    { tr ',' '\n' <<<"$l" | sed 's/$/:SELECT/'; echo database:CONNECT; echo schema:USAGE; } >"$FAKE/grants_$db" ;;
esac
exit 0
X
fake curl <<'X'
#!/bin/bash
echo "curl $*" >>"$FAKE/curl.args"
cfg=""; out=""; url=""; a=("$@"); i=0
while [ "$i" -lt "${#a[@]}" ]; do
  case "${a[$i]}" in -K) cfg="${a[$((i+1))]}"; i=$((i+1)) ;; -o) out="${a[$((i+1))]}"; i=$((i+1)) ;; -w) i=$((i+1)) ;; *) url="${a[$i]}" ;; esac
  i=$((i+1))
done
cp "$cfg" "$FAKE/curl.cfg"
body="$(grep '^data-binary' "$cfg" | sed 's/^data-binary = "@\(.*\)"$/\1/')"; [ -z "$body" ] || cp "$body" "$FAKE/body.json"
echo "$url" >"$FAKE/curl.url"
[ -f "$FAKE/noanswer" ] && exit 7
cat "$FAKE/reply" >"$out" 2>/dev/null || echo '{}' >"$out"
cat "$FAKE/code" 2>/dev/null || printf 200
X
export PATH="$BIN"

run() { local s="$1"; shift; bash "$D/$s" "$@" >"$TMP/out" 2>&1; RC=$?; }
world() {
  rm -rf "${TMP:?}/etc" "${HOME:?}/.config" "${FAKE:?}"/*; mkdir -p "$FAKE/meta" "$FAKE/dbs" "$ETC"
  touch "$FAKE/pg_up" "$FAKE/dbs/catalog" "$FAKE/dbs/catalog_test"
  printf '750 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC" | tr / _)"
}
metaof() { cat "$FAKE/meta/$(printf '%s' "$1" | tr / _)"; }
mode_of() { stat -c %a "$1"; }
claim() { cut -d. -f2 "$ST/test-token.jwt" | tr '_-' '/+' | { cat; echo ==; } | base64 -d 2>/dev/null | grep -o "\"$1\":\(\"[^\"]*\"\|[0-9]*\)" | sed 's/^[^:]*://; s/"//g'; }

# ---- help ----
for s in api-keys.sh api-token.sh api-setup.sh setup-api-role.sh api-client.sh api-run.sh api-install.sh; do
  run "$s" --help; check "$s --help: exit 0 and a Usage line" bash -c "[ $RC -eq 0 ] && grep -q '^Usage:' '$TMP/out'"
  run "$s" --bogus; check "$s: unknown option exit 2" test "$RC" -eq 2
done

# ---- api-keys.sh ----
world; run api-keys.sh --check
check "keys --check on empty: exit 1, nothing created" bash -c "[ $RC -eq 1 ] && [ ! -e '$ST' ]"
run api-keys.sh
check "keys fresh: exit 0, directory and pair created" bash -c "[ $RC -eq 0 ] && grep -q 'state directory: created' '$TMP/out' && grep -q 'key pair: created' '$TMP/out'"
check "keys: directory mode 700, private and public mode 600" bash -c "[ \$(stat -c %a '$ST') = 700 ] && [ \$(stat -c %a '$ST/jwt-private.pem') = 600 ] && [ \$(stat -c %a '$ST/jwt-public.pem') = 600 ]"
check "keys: 2048-bit RSA" bash -c "openssl pkey -in '$ST/jwt-private.pem' -text -noout | grep -q 'Private-Key: (2048 bit'"
check "keys: public key matches the private key" bash -c "[ \"\$(openssl pkey -in '$ST/jwt-private.pem' -pubout)\" = \"\$(cat '$ST/jwt-public.pem')\" ]"
check "keys: private key never printed" bash -c "! grep -q 'PRIVATE KEY' '$TMP/out'"
cp "$ST/jwt-private.pem" "$TMP/priv.before"
run api-keys.sh
check "keys second run: already, key unchanged" bash -c "[ $RC -eq 0 ] && grep -q 'already present' '$TMP/out' && ! grep -q created '$TMP/out' && cmp -s '$TMP/priv.before' '$ST/jwt-private.pem'"
rm -f "$ST/jwt-public.pem"; run api-keys.sh
check "keys: lost public key is derived again from the private key" bash -c "[ $RC -eq 0 ] && grep -q 'public key: created' '$TMP/out' && cmp -s '$TMP/priv.before' '$ST/jwt-private.pem'"
chmod 644 "$ST/jwt-private.pem"; run api-keys.sh
check "keys: private key with a loose mode is refused" bash -c "[ $RC -eq 1 ] && grep -q 'must be mode 600' '$TMP/out'"
chmod 600 "$ST/jwt-private.pem"
run api-keys.sh --rotate
check "keys --rotate: new pair and a warning" bash -c "[ $RC -eq 0 ] && grep -q 'key pair: created' '$TMP/out' && grep -q 'key rotated' '$TMP/out' && ! cmp -s '$TMP/priv.before' '$ST/jwt-private.pem'"
run api-keys.sh --check --rotate; check "keys: --check with --rotate exit 2" test "$RC" -eq 2

# ---- api-token.sh ----
world; run api-token.sh
check "token without keys: exit 1 and the script to run" bash -c "[ $RC -eq 1 ] && grep -q 'run api-keys.sh' '$TMP/out'"
run api-keys.sh; run api-token.sh
check "token fresh: created, mode 600" bash -c "[ $RC -eq 0 ] && grep -q 'token: created' '$TMP/out' && [ \$(stat -c %a '$ST/test-token.jwt') = 600 ]"
check "token: claims iss, aud, sub, iat and exp are all present" bash -c "[ -n '$(claim iss)' ] && [ -n '$(claim aud)' ] && [ -n '$(claim sub)' ] && [ -n '$(claim iat)' ] && [ -n '$(claim exp)' ]"
TOK="$(cat "$ST/test-token.jwt")"
check "token: three dot-separated parts" bash -c "[ \$(tr -cd . <'$ST/test-token.jwt' | wc -c) -eq 2 ]"
check "token: header is RS256 JWT" bash -c "cut -d. -f1 '$ST/test-token.jwt' | tr '_-' '/+' | { cat; echo ==; } | base64 -d 2>/dev/null | grep -q '\"alg\":\"RS256\"'"
check "token: issuer and audience as in api.conf" bash -c "[ \"$(claim iss)\" = novapi ] && [ \"$(claim aud)\" = novarc-catalog ] && [ \"$(claim sub)\" = catalog-api-test ]"
check "token: lifetime is TOKEN_TTL_SECONDS" bash -c "[ \$(( $(claim exp) - $(claim iat) )) -eq 3600 ]"
check "token: signature verifies with openssl against the public key" bash -c "
  cut -d. -f3 '$ST/test-token.jwt' | tr '_-' '/+' | { cat; echo ==; } | base64 -d 2>/dev/null >'$TMP/sig' ;
  cut -d. -f1,2 '$ST/test-token.jwt' | tr -d '\n' | openssl dgst -sha256 -verify '$ST/jwt-public.pem' -signature '$TMP/sig' | grep -q 'Verified OK'"
check "token: never on screen or in a command line" bash -c "! grep -qF '$TOK' '$TMP/out' && ! grep -qF '$TOK' '$FAKE/calls.log' 2>/dev/null"
run api-token.sh
check "token second run: already valid, same token" bash -c "[ $RC -eq 0 ] && grep -q 'already valid' '$TMP/out' && [ \"\$(cat '$ST/test-token.jwt')\" = '$TOK' ]"
run api-token.sh --check; check "token --check on a valid token: exit 0" test "$RC" -eq 0
sleep 1; run api-token.sh --new
check "token --new: replaced" bash -c "[ $RC -eq 0 ] && grep -q 'token: created' '$TMP/out' && [ \"\$(cat '$ST/test-token.jwt')\" != '$TOK' ]"
run api-token.sh --ttl 100 --new; run api-token.sh --check
check "token: a token with less than the minimum left is not valid" bash -c "[ $RC -eq 1 ] && grep -q 'expires in less than' '$TMP/out'"
run api-token.sh --ttl 100
check "token: such a token is replaced and verifies" bash -c "[ $RC -eq 0 ] && grep -q 'token: created' '$TMP/out'"
run api-token.sh --ttl abc; check "token: --ttl needs a number" test "$RC" -eq 2
run api-token.sh --new; sed -i 's/^TOKEN_ISSUER=.*/TOKEN_ISSUER=other/' "$D/api.conf"; run api-token.sh
check "token: a changed issuer in api.conf gives a new token" bash -c "[ $RC -eq 0 ] && grep -q 'token: created' '$TMP/out' && [ \"$(claim iss)\" = other ]"
sed -i 's/^TOKEN_ISSUER=.*/TOKEN_ISSUER=novapi/' "$D/api.conf"
run api-keys.sh --rotate; run api-token.sh --check
check "token: a rotated key invalidates the token" bash -c "[ $RC -eq 1 ] && grep -q 'signature does not match' '$TMP/out'"
run api-token.sh; check "token: and a new one is signed" bash -c "[ $RC -eq 0 ] && grep -q 'token: created' '$TMP/out'"
chmod 644 "$ST/test-token.jwt"; run api-token.sh --check
check "token: a token file with a loose mode is not valid" bash -c "[ $RC -eq 1 ] && grep -q 'not mode 600' '$TMP/out'"

# ---- setup-api-role.sh ----
mkgrants() { :; }
ROLE_TABLES="bundle_version bundle_component sbom release_note robot robot_snapshot v_robot_bundle v_robot_component v_robot_other_package v_robot_bundle_package"
world; rm -f "$FAKE/pg_up"; run setup-api-role.sh
check "role: PostgreSQL down: exit 1" bash -c "[ $RC -eq 1 ] && grep -q 'not reachable' '$TMP/out'"
world; run setup-api-role.sh --check
check "role --check on empty: exit 1, nothing created" bash -c "[ $RC -eq 1 ] && [ ! -e '$ETC/API-DB.secrets' ] && [ ! -e '$FAKE/role' ] && ! grep -q 'CREATE' '$FAKE/stdin.log' 2>/dev/null && ! grep -qE 'sudo install' '$FAKE/calls.log' 2>/dev/null"
run setup-api-role.sh
check "role fresh: exit 0" bash -c "[ $RC -eq 0 ]"
check "role fresh: secrets, role, grants for both databases, self-check" bash -c "grep -q 'secrets file: created' '$TMP/out' && grep -q 'role catalog_api: created' '$TMP/out' && grep -q 'database catalog: created grants' '$TMP/out' && grep -q 'database catalog_test: created grants' '$TMP/out' && grep -q 'self-check as catalog_api: passed' '$TMP/out'"
check "role: secrets file root:novarc 640 through sudo" bash -c "[ \"$(metaof "$ETC/API-DB.secrets")\" = '640 root:novarc' ] && grep -q 'sudo install -o root -g novarc -m 640' '$FAKE/calls.log'"
PW="$(grep '^CATALOG_API_PASSWORD=' "$ETC/API-DB.secrets" | cut -d= -f2-)"
check "role: password is 64 hex chars and differs from the sync role path" bash -c "[[ '$PW' =~ ^[0-9a-f]{64}\$ ]] && [ ! -e '$ETC/DB.secrets' ]"
check "role: password not on screen, in a command line or in SQL text" bash -c "! grep -qF '$PW' '$TMP/out' && ! grep -qF '$PW' '$FAKE/calls.log' && ! grep -qF '$PW' '$FAKE/stdin.log'"
check "role: SQL carries a SCRAM verifier and no extra rights" bash -c "grep -q \"PASSWORD 'SCRAM-SHA-256\\\$4096:\" '$FAKE/stdin.log' && grep -q 'NOSUPERUSER NOCREATEDB NOCREATEROLE' '$FAKE/stdin.log'"
check "role: password reaches the role login only through a 0600 password file" bash -c "grep -qF ':$PW' '$FAKE/pgpass.seen'"
check "role: grants are SELECT on exactly the ten objects" bash -c "g=\$(grep '^GRANT SELECT ON' '$FAKE/stdin.log' | head -1); [ \"\$g\" = 'GRANT SELECT ON bundle_version,bundle_component,sbom,release_note,robot,robot_snapshot,v_robot_bundle,v_robot_component,v_robot_other_package,v_robot_bundle_package TO catalog_api;' ]"
check "role: everything else is revoked first, no write grant anywhere" bash -c "grep -q '^REVOKE ALL ON ALL TABLES IN SCHEMA public FROM catalog_api;' '$FAKE/stdin.log' && ! grep -qE 'GRANT (INSERT|UPDATE|DELETE|ALL|TRUNCATE)' '$FAKE/stdin.log'"
check "role: self-check proves reads, an unlisted table, and the writes" bash -c "grep -q 'PASS catalog: read of robot_snapshot_entry refused' '$TMP/out' && grep -q 'PASS catalog: INSERT refused' '$TMP/out' && grep -q 'PASS catalog: UPDATE refused' '$TMP/out' && grep -q 'PASS catalog: DELETE refused' '$TMP/out' && grep -q 'PASS catalog: TRUNCATE refused' '$TMP/out' && grep -q 'PASS catalog: CREATE TABLE refused' '$TMP/out'"
check "role: every probe runs inside a transaction that is rolled back" bash -c "grep -c '^ROLLBACK;' '$FAKE/stdin.log' | grep -qE '^[1-9]'"
check "role: no temporary file left behind" bash -c "shopt -s nullglob dotglob; f=('$TMP/mk'/*); [ \${#f[@]} -eq 0 ]"
: >"$FAKE/calls.log"; : >"$FAKE/stdin.log"; run setup-api-role.sh
check "role second run: already everywhere, nothing created, no grant call" bash -c "[ $RC -eq 0 ] && grep -q 'secrets file: already' '$TMP/out' && grep -q 'role catalog_api: already' '$TMP/out' && grep -q 'grants already exactly' '$TMP/out' && ! grep -q created '$TMP/out' && ! grep -q 'GRANT' '$FAKE/stdin.log' && ! grep -q 'sudo install' '$FAKE/calls.log'"
echo "robot_snapshot_entry:SELECT" >>"$FAKE/grants_catalog"; sort -o "$FAKE/grants_catalog" "$FAKE/grants_catalog"; run setup-api-role.sh --check
check "role --check: a grant beyond the list is reported, exit 1" bash -c "[ $RC -eq 1 ] && grep -q 'grants differ' '$TMP/out'"
run setup-api-role.sh
check "role: a grant beyond the list is revoked again" bash -c "[ $RC -eq 0 ] && grep -q 'database catalog: created grants' '$TMP/out' && ! grep -q 'robot_snapshot_entry:SELECT' '$FAKE/grants_catalog'"
touch "$FAKE/writable"; run setup-api-role.sh
check "role: a role that can write fails the self-check, exit 1" bash -c "[ $RC -eq 1 ] && grep -q 'FAIL catalog: INSERT was not refused' '$TMP/out'"
rm -f "$FAKE/writable"; touch "$FAKE/create_ok"; run setup-api-role.sh
check "role: CREATE TABLE allowed is a warning, not a failure" bash -c "[ $RC -eq 0 ] && grep -q 'CREATE TABLE is allowed' '$TMP/out'"
rm -f "$FAKE/create_ok"; touch "$FAKE/missing_catalog_test"; rm -f "$FAKE/grants_catalog_test"; run setup-api-role.sh
check "role: test database without tables: CONNECT granted, exit 0" bash -c "[ $RC -eq 0 ] && grep -q 'database catalog_test: created CONNECT' '$TMP/out' && [ -f '$FAKE/connect_catalog_test' ] && ! grep -q 'GRANT SELECT.*catalog_test' '$TMP/out'"
run setup-api-role.sh
check "role: test database without tables, second run: already" bash -c "[ $RC -eq 0 ] && grep -q 'database catalog_test: already CONNECT only' '$TMP/out'"
rm -f "$FAKE/connect_catalog_test"; run setup-api-role.sh --check
check "role --check: CONNECT missing on the test database: exit 1, nothing granted" bash -c "[ $RC -eq 1 ] && grep -q 'catalog_test: CONNECT missing' '$TMP/out' && [ ! -f '$FAKE/connect_catalog_test' ]"
rm -f "$FAKE/missing_catalog_test"; touch "$FAKE/missing_catalog"; run setup-api-role.sh
check "role: main database not migrated: exit 1 and the script to run" bash -c "[ $RC -eq 1 ] && grep -q 'cat-ctl.sh migrate' '$TMP/out'"
rm -f "$FAKE/missing_catalog"; PW1="$PW"; run setup-api-role.sh --reset-password; PW2="$(grep '^CATALOG_API_PASSWORD=' "$ETC/API-DB.secrets" | cut -d= -f2-)"
check "role --reset-password: new password stored, role password changed" bash -c "[ $RC -eq 0 ] && [ '$PW1' != '$PW2' ] && grep -q 'password reset' '$TMP/out' && ! grep -qF '$PW2' '$TMP/out'"
world; rm -f "$ETC/x"; rm -rf "$ETC"; run setup-api-role.sh
check "role: no conf directory: exit 1 and the script to run" bash -c "[ $RC -eq 1 ] && grep -q 'run setup-database.sh' '$TMP/out'"

# ---- api-setup.sh ----
world; run api-setup.sh
check "setup without keys: exit 1 and the script to run" bash -c "[ $RC -eq 1 ] && grep -q 'run api-keys.sh' '$TMP/out'"
run api-keys.sh; run api-setup.sh --check
check "setup --check on empty: exit 1, nothing written" bash -c "[ $RC -eq 1 ] && [ ! -e '$ETC/jwt-public.pem' ] && [ ! -e '$ETC/catalog-server.toml' ]"
run api-setup.sh
check "setup without the role secrets: files written, env refused, exit 1" bash -c "[ $RC -eq 1 ] && grep -q 'public key: created' '$TMP/out' && grep -q 'server config: created' '$TMP/out' && grep -q 'run setup-api-role.sh first' '$TMP/out' && [ ! -e '$ETC/catalog-server.env' ]"
check "setup: public key is the state public key, mode 644 root:novarc" bash -c "cmp -s '$ST/jwt-public.pem' '$ETC/jwt-public.pem' && [ \"$(metaof "$ETC/jwt-public.pem")\" = '644 root:novarc' ]"
check "setup: config holds the keys of the TRD" bash -c "f='$ETC/catalog-server.toml'; grep -q '^bind = \"127.0.0.1:1\"' \$f && grep -q '^issuer = \"novapi\"' \$f && grep -q '^audience = \"novarc-catalog\"' \$f && grep -q '^public_key_path = \"$ETC/jwt-public.pem\"' \$f && grep -q '^leeway_seconds = 30' \$f && grep -q '^max_connections = 5' \$f && grep -q '^connect_timeout_secs = 5' \$f && grep -q '^level = \"info\"' \$f"
check "setup: config has no database URL or password" bash -c "! grep -qiE 'postgres|password|url' '$ETC/catalog-server.toml'"
check "setup: config root:novarc 640" bash -c "[ \"$(metaof "$ETC/catalog-server.toml")\" = '640 root:novarc' ]"
printf 'CATALOG_API_ROLE=catalog_api\nCATALOG_API_PASSWORD=apiPw0123456789\n' >"$ETC/API-DB.secrets"; printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC/API-DB.secrets" | tr / _)"
printf 'OTHER=1\nLAST=2\n' >"$ETC/catalog-server.env"; printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC/catalog-server.env" | tr / _)"
: >"$FAKE/calls.log"; run api-setup.sh
check "setup with the secrets: env line added, other lines kept, exit 0" bash -c "[ $RC -eq 0 ] && grep -q 'env file: created CATALOG_SERVER_DATABASE__URL' '$TMP/out' && grep -qx 'CATALOG_SERVER_DATABASE__URL=postgres://catalog_api:apiPw0123456789@127.0.0.1:5432/catalog' '$ETC/catalog-server.env' && grep -qx OTHER=1 '$ETC/catalog-server.env' && grep -qx LAST=2 '$ETC/catalog-server.env'"
check "setup: env file root:novarc 640" bash -c "[ \"$(metaof "$ETC/catalog-server.env")\" = '640 root:novarc' ]"
check "setup: password not on screen or in a command line" bash -c "! grep -q apiPw0123456789 '$TMP/out' && ! grep -q apiPw0123456789 '$FAKE/calls.log'"
check "setup: config and public key already there, not rewritten" bash -c "grep -q 'public key: already' '$TMP/out' && grep -q 'server config: already' '$TMP/out'"
: >"$FAKE/calls.log"; run api-setup.sh
check "setup second run: already everywhere, no install call" bash -c "[ $RC -eq 0 ] && [ \$(grep -c already '$TMP/out') -ge 4 ] && ! grep -q created '$TMP/out' && ! grep -q 'sudo install' '$FAKE/calls.log'"
sed -i 's/^LEEWAY_SECONDS=.*/LEEWAY_SECONDS=45/' "$D/api.conf"; run api-setup.sh
check "setup: a changed setting replaces the config after a backup" bash -c "[ $RC -eq 0 ] && grep -q 'server config: replaced' '$TMP/out' && grep -q '^leeway_seconds = 45' '$ETC/catalog-server.toml' && ls '$ETC'/catalog-server.toml.bak-* >/dev/null && grep -q '^leeway_seconds = 30' '$ETC'/catalog-server.toml.bak-*"
sed -i 's/^LEEWAY_SECONDS=.*/LEEWAY_SECONDS=30/' "$D/api.conf"
run api-keys.sh --rotate; run api-setup.sh
check "setup: a rotated key is installed again" bash -c "[ $RC -eq 0 ] && grep -q 'public key: created' '$TMP/out' && cmp -s '$ST/jwt-public.pem' '$ETC/jwt-public.pem'"
printf 'OTHER=1\nCATALOG_SERVER_DATABASE__URL=postgres://old\n' >"$ETC/catalog-server.env"; run api-setup.sh
check "setup: an env line with another URL is replaced in place" bash -c "[ $RC -eq 0 ] && grep -qx 'CATALOG_SERVER_DATABASE__URL=postgres://catalog_api:apiPw0123456789@127.0.0.1:5432/catalog' '$ETC/catalog-server.env' && [ \$(grep -c '^CATALOG_SERVER_DATABASE__URL=' '$ETC/catalog-server.env') -eq 1 ]"

# ---- api-client.sh ----
world; run api-keys.sh; run api-token.sh
TOK="$(cat "$ST/test-token.jwt")"
echo '{"found":[],"not_found":[]}' >"$FAKE/reply"
run api-client.sh batch luna-7:7.0.2 novarc-bundle-tigmig-7:1:7.0.2~rc1 --raw
check "client batch: HTTP 200, exit 0, reply printed" bash -c "[ $RC -eq 0 ] && grep -q 'HTTP 200 POST /bundle-versions/batch' '$TMP/out' && grep -q '\"not_found\"' '$TMP/out'"
check "client batch: prefix added, version after the first colon" bash -c "[ \"\$(cat '$FAKE/body.json')\" = '{\"pairs\":[{\"bundle\":\"novarc-bundle-luna-7\",\"version\":\"7.0.2\"},{\"bundle\":\"novarc-bundle-tigmig-7\",\"version\":\"1:7.0.2~rc1\"}]}' ]"
check "client: URL from API_BIND" has "http://127.0.0.1:1/bundle-versions/batch" "$FAKE/curl.url"
check "client: the token is in the curl config file, not in a command line" bash -c "grep -qF 'Authorization: Bearer $TOK' '$FAKE/curl.cfg' && ! grep -qF '$TOK' '$FAKE/curl.args' && ! grep -qF '$TOK' '$TMP/out'"
check "client: no curl config file left behind" bash -c "shopt -s nullglob dotglob; f=('$TMP/mk'/*); [ \${#f[@]} -eq 0 ]"
run api-client.sh list --page 2 --per-page 10 --bundle novarc-bundle-luna-7 --released true --stage prod --raw
check "client list: GET with the query" bash -c "[ $RC -eq 0 ] && grep -q 'http://127.0.0.1:1/bundle-versions?page=2&per_page=10&bundle=novarc-bundle-luna-7&released=true&stage=prod' '$FAKE/curl.url' && ! grep -q '^data-binary' '$FAKE/curl.cfg'"
run api-client.sh list --raw; check "client list: no options, no query" has "http://127.0.0.1:1/bundle-versions" "$FAKE/curl.url"
run api-client.sh robots NovAI-1113 novai-test:SWR-8101 novarc-data-us-west-2-cat-prod:1555 synthetic-e2e:SYNTHETIC-1 --raw
check "client robots: no bucket, key mapped to its bucket, full bucket kept, unknown bucket kept" bash -c "[ \"\$(cat '$FAKE/body.json')\" = '{\"robots\":[{\"robot_id\":\"NovAI-1113\"},{\"robot_id\":\"SWR-8101\",\"bucket\":\"novarc-data-us-west-2-novai-test\"},{\"robot_id\":\"1555\",\"bucket\":\"novarc-data-us-west-2-cat-prod\"},{\"robot_id\":\"SYNTHETIC-1\",\"bucket\":\"synthetic-e2e\"}]}' ]"
run api-client.sh robots x --no-token --raw
check "client --no-token: no Authorization header" bash -c "! grep -q Authorization '$FAKE/curl.cfg'"
echo 401 >"$FAKE/code" 2>/dev/null; printf 401 >"$FAKE/code"; run api-client.sh batch a:1 --raw
check "client: a 401 reply: exit 1, status shown" bash -c "[ $RC -eq 1 ] && grep -q 'HTTP 401' '$TMP/out'"
rm -f "$FAKE/code"; touch "$FAKE/noanswer"; run api-client.sh batch a:1
check "client: no answer: exit 1 and the script to run" bash -c "[ $RC -eq 1 ] && grep -q 'start the server with api-run.sh' '$TMP/out'"
rm -f "$FAKE/noanswer"
run api-client.sh batch 'a"b:1'; check "client: a quote in a value is refused, exit 2" test "$RC" -eq 2
run api-client.sh batch nocolon; check "client: a pair without a colon is refused, exit 2" test "$RC" -eq 2
run api-client.sh batch; check "client: batch without pairs, exit 2" test "$RC" -eq 2
run api-client.sh list extra; check "client: list with an argument, exit 2" test "$RC" -eq 2
run api-client.sh batch a:1 --page 2; check "client: --page belongs to list, exit 2" test "$RC" -eq 2
run api-client.sh nothing; check "client: unknown command, exit 2" test "$RC" -eq 2
rm -rf "$ST"; run api-client.sh list
check "client without a token: exit 1 and the scripts to run" bash -c "[ $RC -eq 1 ] && grep -q 'run api-keys.sh and api-token.sh' '$TMP/out'"

# ---- api-run.sh ----
world; run api-keys.sh; run api-setup.sh >/dev/null
printf 'CATALOG_API_ROLE=catalog_api\nCATALOG_API_PASSWORD=apiPw0123456789\n' >"$ETC/API-DB.secrets"; printf '640 root:novarc\n' >"$FAKE/meta/$(printf '%s' "$ETC/API-DB.secrets" | tr / _)"
run api-setup.sh
SRVBIN="$CR/target/release/catalog-server"; mkdir -p "$(dirname "$SRVBIN")"
cat >"$SRVBIN" <<'X'
#!/bin/bash
{ echo "ARGS $*"; echo "URL=${CATALOG_SERVER_DATABASE__URL:+set}"; echo "LEAK=${SHELL_LEAK-unset}"; echo "HOME=$HOME"; } >"$FAKE/server.log"
exit 0
X
sed -i "s|\$FAKE|$FAKE|" "$SRVBIN"; chmod +x "$SRVBIN"
run api-install.sh
check "install without the service user: copied and verified, then the user is named missing, exit 1" bash -c "[ $RC -eq 1 ] && grep -q 'install: created $TMP/opt/catalog-server' '$TMP/out' && cmp -s '$SRVBIN' '$TMP/opt/catalog-server' && grep -q 'user novarc: missing' '$TMP/out'"
touch "$FAKE/novarc_user"; run api-install.sh
check "install second run: already, no install call, novarc can execute" bash -c "[ $RC -eq 0 ] && grep -q 'install: already' '$TMP/out' && grep -q 'novarc can execute' '$TMP/out' && ! grep -q created '$TMP/out'"
: >"$FAKE/calls.log"; run api-install.sh >/dev/null; check "install second run: no sudo install" bash -c "! grep -q 'sudo install' '$FAKE/calls.log'"
touch -d '2 days ago' "$SRVBIN"; touch "$CR/src.rs"
run api-install.sh --check; check "install --check: reports the age and a newer source, exit 0" bash -c "[ $RC -eq 0 ] && grep -q '2 days ago' '$TMP/out' && grep -q 'older than $CR/src.rs' '$TMP/out'"
rm -f "$CR/src.rs"; touch -d '2 days ago' "$SRVBIN"
printf '# changed\n' >>"$SRVBIN"
run api-install.sh --check; check "install --check: installed copy differs: exit 1, nothing copied" bash -c "[ $RC -eq 1 ] && grep -q 'different from the build' '$TMP/out' && ! cmp -s '$SRVBIN' '$TMP/opt/catalog-server'"
run api-run.sh --check; check "run --check: warns that the installed binary differs from the build, exit 0" bash -c "[ $RC -eq 0 ] && grep -q 'binary: differs from the build' '$TMP/out' && grep -q 'binary: $TMP/opt/catalog-server, modified' '$TMP/out'"
run api-install.sh >/dev/null
rm -f "$FAKE/novarc_user"; run api-run.sh --check
check "run --check without the service user: exit 1 and says so" bash -c "[ $RC -eq 1 ] && grep -q 'user novarc: missing' '$TMP/out'"
touch "$FAKE/novarc_user"; run api-run.sh --check
check "run --check with everything in place: exit 0, server not started" bash -c "[ $RC -eq 0 ] && grep -q 'checks: binary' '$TMP/out' && [ ! -e '$FAKE/server.log' ]"
SHELL_LEAK=leaked run api-run.sh
check "run: starts the server as the service user with the config" bash -c "[ $RC -eq 0 ] && grep -q 'sudo -u novarc env -i' '$FAKE/calls.log' && grep -q \"ARGS --config $ETC/catalog-server.toml\" '$FAKE/server.log'"
check "run: the database URL reaches the server through its environment only" bash -c "grep -q '^URL=set' '$FAKE/server.log' && ! grep -q apiPw0123456789 '$FAKE/calls.log' && ! grep -q apiPw0123456789 '$TMP/out' && ! grep -q apiPw0123456789 '$FAKE/server.log'"
check "run: nothing of the shell environment is passed on, HOME is the service home" bash -c "grep -q '^LEAK=unset' '$FAKE/server.log' && grep -q '^HOME=$TMP/nhome' '$FAKE/server.log'"
rm -f "$ETC/catalog-server.env"; rm -f "$FAKE/server.log"; run api-run.sh
check "run: a missing env file: exit 1, the scripts to run, server not started" bash -c "[ $RC -eq 1 ] && grep -q 'env file: missing' '$TMP/out' && grep -q 'run setup-api-role.sh and api-setup.sh' '$TMP/out' && [ ! -e '$FAKE/server.log' ]"
run api-setup.sh >/dev/null; rm -f "$TMP/opt/catalog-server"; run api-run.sh
check "run: a missing installed binary: exit 1 and names api-install.sh" bash -c "[ $RC -eq 1 ] && grep -q 'binary: not installed' '$TMP/out' && grep -q 'api-install.sh' '$TMP/out'"
rm -f "$SRVBIN"; run api-install.sh
check "install: no built binary: exit 1 and names cat-ctl.sh build" bash -c "[ $RC -eq 1 ] && grep -q 'built binary: missing' '$TMP/out' && grep -q 'cat-ctl.sh build' '$TMP/out'"
rm -f "$ETC/catalog-server.toml" "$ETC/jwt-public.pem"; run api-run.sh --check
check "run: missing config and public key are named with their scripts" bash -c "grep -q 'config: missing' '$TMP/out' && grep -q 'api-setup.sh' '$TMP/out' && grep -q 'public key: missing' '$TMP/out'"

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

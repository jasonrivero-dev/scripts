#!/usr/bin/env bash
# Tests purge-catalog.sh with fake sudo, psql, apt and cargo on a private PATH. Never touches a real database or package.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; export BIN FAKE HOME="$TMP/home" TMP
R="$TMP/repo"; EXT="$TMP/ext"
mkdir -p "$R/lib" "$R/catalog-server" "$BIN" "$FAKE" "$HOME/dev/catalog-server" "$EXT" "$TMP/mk"
export TMPDIR="$TMP/mk"
cp "$SRC/../lib/dev-log-lib" "$R/lib/"
cp "$SRC/purge-catalog.sh" "$SRC/database.conf" "$SRC/api.conf" "$SRC/prerequisites.conf" "$SRC/protected-lib.sh" "$R/catalog-server/"
ETC="$TMP/etc/catalog"
sed -i "s|^CONF_DIR=.*|CONF_DIR=$ETC|; s|^SECRETS_FILE=.*|SECRETS_FILE=$ETC/DB.secrets|; s|^ENV_FILE=.*|ENV_FILE=$ETC/catalog.env|" "$R/catalog-server/database.conf"
cp "$R/catalog-server/database.conf" "$TMP/database.conf.base"
sed -i "s|^AWSCLI_INSTALL_DIR=.*|AWSCLI_INSTALL_DIR=$EXT/aws-cli|; s|^AWSCLI_BIN_DIR=.*|AWSCLI_BIN_DIR=$EXT/bin|" "$R/catalog-server/prerequisites.conf"
P="$R/catalog-server/purge-catalog.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm rmdir mktemp date touch cp chmod mv stat basename ln ls install; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done
fake() { cat >"$BIN/$1"; chmod +x "$BIN/$1"; }
fake sudo <<'X'
#!/bin/bash
echo "sudo $*" >>"$FAKE/calls.log"
[ "$1" = -u ] && shift 2
if [ "$1" = install ]; then shift; a=(); while [ "$#" -gt 0 ]; do case "$1" in -o|-g) shift 2 ;; *) a+=("$1"); shift ;; esac; done; exec install "${a[@]}"; fi
if [ "$1" = rm ]; then for a in "$@"; do case "$a" in -*|rm) ;; "$TMP"/*) ;; *) echo "ESCAPE rm $a" >>"$FAKE/calls.log"; exit 99 ;; esac; done; fi
exec "$@"
X
fake pg_isready <<'X'
#!/bin/sh
[ -f "$FAKE/pg_up" ]
X
fake psql <<'X'
#!/bin/bash
echo "psql $*" >>"$FAKE/calls.log"
[ -f "$FAKE/psql_fail" ] && { echo "sudo: a password is required" >&2; exit 1; }
sql=""; a=("$@"); i=0
while [ "$i" -lt "${#a[@]}" ]; do case "${a[$i]}" in -c|-tAc) sql="${a[$((i+1))]}"; i=$((i+1)) ;; esac; i=$((i+1)); done
case "$sql" in
  *pg_database*) n="${sql#*datname=\'}"; n="${n%%\'*}"; [ -f "$FAKE/dbs/$n" ] && echo 1 ;;
  *pg_roles*) n="${sql#*rolname=\'}"; n="${n%%\'*}"; [ -f "$FAKE/roles/$n" ] && echo 1 ;;
  "DROP DATABASE IF EXISTS "*) n="${sql#DROP DATABASE IF EXISTS }"; n="${n%% *}"; rm -f "$FAKE/dbs/$n" ;;
  "DROP ROLE IF EXISTS "*) n="${sql#DROP ROLE IF EXISTS }"; rm -f "$FAKE/roles/$n" ;;
esac
exit 0
X
fake dpkg-query <<'X'
#!/bin/bash
for a in "$@"; do pkg="$a"; done
[ -f "$FAKE/apt/$pkg" ] && printf 'install ok installed'
X
fake apt-get <<'X'
#!/bin/bash
echo "apt-get $*" >>"$FAKE/calls.log"
if [ "$1" = -s ]; then echo "Remv $3 [1.0]"; [ -f "$FAKE/apt-extra/$3" ] && sed 's/^/Remv /' "$FAKE/apt-extra/$3"; exit 0; fi
[ "$1" = remove ] && rm -f "$FAKE/apt/$3"
X
fake cargo <<'X'
#!/bin/bash
echo "cargo $*" >>"$FAKE/calls.log"
[ "$1 $2" = "install --list" ] && for f in "$FAKE"/cargo/*; do [ -f "$f" ] && echo "$(basename "$f") v0.8.2:"; done
[ "$1" = uninstall ] && rm -f "$FAKE/cargo/$2"
exit 0
X
fake rustup <<'X'
#!/bin/bash
echo "rustup $*" >>"$FAKE/calls.log"
[ "$1 $2" = "component list" ] && for f in "$FAKE"/comp/*; do [ -f "$f" ] && echo "$(basename "$f")-x86_64-unknown-linux-gnu (installed)"; done
[ "$1 $2" = "component remove" ] && rm -f "$FAKE/comp/$3"
exit 0
X
fake systemctl <<'X'
#!/bin/sh
echo "systemctl $*" >>"$FAKE/calls.log"
case "$1" in is-enabled|is-active) [ -f "$FAKE/svc" ] ;; disable) rm -f "$FAKE/svc" ;; esac
X
export PATH="$BIN"
SECDIR="$ETC"
SECRETS="$SECDIR/DB.secrets"
MAN="$R/novhub-local-stack/.state/catalog-install/manifest.tsv"
ENVF="$ETC/catalog.env"
OTHERSEC="$ETC/catalog-sync.toml"
EVID="$R/novhub-local-stack/.state/s3-discovery/evidence.txt"
CALLS="$FAKE/calls.log"
run() { bash "$P" "$@" >"$TMP/out" 2>&1 </dev/null; RC=$?; }
runin() { local input="$1"; shift; printf '%s\n' "$input" | bash "$P" "$@" >"$TMP/out" 2>&1; RC=$?; }

world() {
  rm -rf "$R/novhub-local-stack" "$FAKE" "$EXT" "$ETC"
  mkdir -p "$FAKE/dbs" "$FAKE/roles" "$FAKE/apt" "$FAKE/apt-extra" "$FAKE/cargo" "$FAKE/comp" "$EXT/bin" "$EXT/aws-cli" \
    "$SECDIR" "$(dirname "$MAN")" "$(dirname "$OTHERSEC")" "$(dirname "$EVID")"
  touch "$FAKE/pg_up" "$FAKE/svc" "$FAKE/dbs/catalog" "$FAKE/dbs/catalog_test" "$FAKE/roles/catalog" "$FAKE/roles/catalog_api" "$FAKE/dbs/swrdb_aggr" "$FAKE/roles/other_app" "$FAKE/dbs/postgres" "$FAKE/dbs/template0" "$FAKE/dbs/template1" "$FAKE/roles/postgres"
  touch "$FAKE/apt/cmake" "$FAKE/apt/postgresql" "$FAKE/apt/postgresql-client" "$FAKE/apt/pkg-unlisted" "$FAKE/cargo/sqlx-cli" "$FAKE/cargo/other-tool" "$FAKE/comp/clippy"
  echo secret >"$SECRETS"; chmod 600 "$SECRETS"
  echo other >"$OTHERSEC"; echo evidence >"$EVID"
  printf 'OTHER=1\nCATALOG_SYNC_DATABASE__URL=postgres://catalog:pw@127.0.0.1:5432/catalog\nLAST=2\n' >"$ENVF"
  printf 'apt\tcmake\napt\tpostgresql\napt\tpostgresql-client\nservice\tpostgresql\nrustup\t%s\nrustup-component\tclippy\ncargo\tsqlx-cli\nawscli\t%s\n' \
    "$HOME" "$EXT/aws-cli" >"$MAN"
  ln -s "$EXT/aws-cli/dist/aws" "$EXT/bin/aws"; mkdir -p "$EXT/aws-cli/dist"
  : >"$CALLS"
}
conf_set() { sed -i "s|^$1=.*|$1=$2|" "$R/catalog-server/database.conf"; }
conf_orig() { cp "$TMP/database.conf.base" "$R/catalog-server/database.conf"; }
no_psql_drop() { ! grep -q 'DROP' "$CALLS"; }
db_exists() { [ -f "$FAKE/dbs/$1" ]; }
role_exists() { [ -f "$FAKE/roles/$1" ]; }

check "help exits 0 and lists the options" bash -c "bash '$P' --help | grep -q -- '--remove-postgresql' && bash '$P' -h >/dev/null"
run --bogus
check "unknown option: exit 2" test "$RC" -eq 2

world; run --check
check "check: exit 1 while items remain" test "$RC" -eq 1
check "check: lists database as present" has "[present] database          catalog" "$TMP/out"
check "check: changed nothing (database)" db_exists catalog
check "check: changed nothing (secrets)" test -f "$SECRETS"
check "check: changed nothing (env value)" has "CATALOG_SYNC_DATABASE__URL=postgres" "$ENVF"
check "check: no DROP and no apt remove" bash -c "! grep -qE 'DROP|apt-get remove|cargo uninstall|rustup component remove' '$CALLS'"
check "check: postgresql rows are kept" has "[kept]    apt               postgresql" "$TMP/out"
check "check: rustup row is kept" has "[kept]    rustup" "$TMP/out"

world; runin "no"
check "cancel: exit 0" test "$RC" -eq 0
check "cancel: says nothing changed" has "Cancelled. Nothing changed." "$TMP/out"
check "cancel: database still there" db_exists catalog
check "cancel: no DROP" no_psql_drop
runin "purge catalog extra"
check "cancel on a wrong phrase" has "Cancelled" "$TMP/out"

world; runin "purge catalog"
check "purge: exit 0" test "$RC" -eq 0
check "purge: says verified" has "purged: verified" "$TMP/out"
check "purge: database catalog gone" bash -c "! test -f '$FAKE/dbs/catalog'"
check "purge: role catalog gone" bash -c "! test -f '$FAKE/roles/catalog'"
check "purge: role catalog_api gone" bash -c "! test -f '$FAKE/roles/catalog_api'"
check "purge: plan lists the api role as present" has "[present] api-role          catalog_api" "$TMP/out"
check "purge: swrdb_aggr untouched" db_exists swrdb_aggr
check "purge: postgres db untouched" db_exists postgres
check "purge: other role untouched" role_exists other_app
check "purge: postgres role untouched" role_exists postgres
check "purge: DROP names only catalog, catalog_test and the roles catalog and catalog_api" bash -c "grep DROP '$CALLS' | grep -v 'DROP DATABASE IF EXISTS catalog WITH (FORCE)' | grep -v 'DROP DATABASE IF EXISTS catalog_test WITH (FORCE)' | grep -vE 'DROP ROLE IF EXISTS (catalog|catalog_api)$'; test \$? -eq 1"
check "purge: test database catalog_test gone" bash -c "! test -f '$FAKE/dbs/catalog_test'"
check "purge: secrets removed through sudo rm of that exact path" has "sudo rm -f $SECRETS" "$CALLS"
check "purge: env value emptied through sudo install, keeping root:novarc and the mode" has "sudo install -o root -g novarc -m 640" "$CALLS"
check "purge: no temporary env copy left" bash -c "shopt -s nullglob dotglob; f=('$TMP/mk'/*); [ \${#f[@]} -eq 0 ]"
check "purge: secrets file gone" bash -c "! test -e '$SECRETS'"
check "purge: the directory, its group and other files stay" bash -c "test -d '$SECDIR' && test -f '$OTHERSEC'"
check "purge: s3-discovery evidence untouched" test -f "$EVID"
check "purge: env url emptied" has "CATALOG_SYNC_DATABASE__URL=" "$ENVF"
check "purge: env url has no password left" hasnt "pw@" "$ENVF"
check "purge: other env lines preserved" bash -c "grep -qx 'OTHER=1' '$ENVF' && grep -qx 'LAST=2' '$ENVF'"
check "purge: env file kept" test -f "$ENVF"
check "purge: cmake (manifest apt) removed" bash -c "! test -f '$FAKE/apt/cmake'"
check "purge: unlisted apt package untouched" test -f "$FAKE/apt/pkg-unlisted"
check "purge: postgresql package kept" test -f "$FAKE/apt/postgresql"
check "purge: postgresql-client kept" test -f "$FAKE/apt/postgresql-client"
check "purge: apt used remove, never purge or autoremove" bash -c "! grep -qE 'apt-get (purge|autoremove)' '$CALLS' && ! grep -qE 'apt-get .*(--purge|autoremove)' '$CALLS'"
check "purge: no systemctl call without --remove-postgresql" bash -c "! grep -q systemctl '$CALLS'"
check "purge: sqlx-cli removed" bash -c "! test -f '$FAKE/cargo/sqlx-cli'"
check "purge: other cargo tool untouched" test -f "$FAKE/cargo/other-tool"
check "purge: clippy removed" bash -c "! test -f '$FAKE/comp/clippy'"
check "purge: rustup never uninstalled" bash -c "! grep -qE 'rustup (self|toolchain|uninstall)' '$CALLS' && test -d '$HOME'"
check "purge: aws cli dir removed" bash -c "! test -e '$EXT/aws-cli'"
check "purge: aws symlink removed" bash -c "! test -L '$EXT/bin/aws'"
check "purge: no sudo rm outside the sandbox" bash -c "! grep -q ESCAPE '$CALLS'"
check "purge: manifest keeps only the kept rows" bash -c "grep -q 'postgresql' '$MAN' && ! grep -q 'cmake' '$MAN' && ! grep -q sqlx '$MAN'"
run --check
check "check after purge: exit 0 (kept rows are not leftovers)" test "$RC" -eq 0
check "check after purge: says clean" has "clean: nothing of the catalog work is present" "$TMP/out"

run --yes
check "second purge: exit 0" test "$RC" -eq 0
check "second purge: already clean" has "already clean" "$TMP/out"

world; run --yes
check "--yes skips the prompt" test "$RC" -eq 0
check "--yes: purged" has "purged: verified" "$TMP/out"

world; run --yes --remove-postgresql
check "remove-postgresql: needs the second phrase, refused on no stdin" test "$RC" -eq 0
check "remove-postgresql: without the phrase postgresql stays" test -f "$FAKE/apt/postgresql"
check "remove-postgresql: without the phrase no systemctl disable" bash -c "! grep -q 'systemctl disable' '$CALLS'"
world; printf 'purge catalog\nremove postgresql\n' | bash "$P" --remove-postgresql >"$TMP/out" 2>&1; RC=$?
check "remove-postgresql with both phrases: exit 0" test "$RC" -eq 0
check "remove-postgresql: postgresql package removed" bash -c "! test -f '$FAKE/apt/postgresql'"
check "remove-postgresql: only manifest postgres packages" test -f "$FAKE/apt/pkg-unlisted"
check "remove-postgresql: service disabled" has "systemctl disable --now postgresql" "$CALLS"
check "remove-postgresql: swrdb_aggr data untouched" db_exists swrdb_aggr

world; echo "postgresql-common" >"$FAKE/apt-extra/cmake"; run --yes
check "apt removal refused when it would remove more" has "would also remove postgresql-common" "$TMP/out"
check "apt refused: cmake still installed" test -f "$FAKE/apt/cmake"
check "apt refused: no real remove call" bash -c "! grep -q '^apt-get remove' '$CALLS'"
check "apt refused: exit 1, not reported purged" test "$RC" -eq 1
check "apt refused: the rest was still purged" bash -c "! test -f '$FAKE/dbs/catalog'"

world; printf 'apt\tpkg-unlisted\n' >>"$MAN"; run --yes
check "apt row in manifest only: a listed unlisted package is removed, nothing else" bash -c "! test -f '$FAKE/apt/pkg-unlisted' && test -f '$FAKE/apt/postgresql'"
world; printf 'apt\t../etc;rm\n' >>"$MAN"; run --yes
check "bad apt name in manifest: left in place" has "[kept]    apt               ../etc;rm" "$TMP/out"
check "bad apt name: never passed to apt-get" bash -c "! grep -q 'etc;rm' '$CALLS'"
world; : >"$MAN"; run --yes
check "empty manifest: cmake not removed" test -f "$FAKE/apt/cmake"
check "empty manifest: sqlx-cli not removed" test -f "$FAKE/cargo/sqlx-cli"
check "empty manifest: clippy not removed" test -f "$FAKE/comp/clippy"
check "empty manifest: aws cli not removed" test -d "$EXT/aws-cli"
world; rm -f "$MAN"; run --yes
check "no manifest: tools not removed" bash -c "test -f '$FAKE/apt/cmake' && test -f '$FAKE/cargo/sqlx-cli'"
check "no manifest: database and role still purged" bash -c "! test -f '$FAKE/dbs/catalog' && ! test -f '$FAKE/roles/catalog'"

world; : >"$MAN"; run --yes --tool sqlx-cli
check "--tool cargo: sqlx-cli removed without a manifest row" bash -c "! test -f '$FAKE/cargo/sqlx-cli'"
check "--tool cargo: other cargo tool untouched" test -f "$FAKE/cargo/other-tool"
world; : >"$MAN"; run --yes --tool cmake
check "--tool apt tool: refused with exit 2" test "$RC" -eq 2
check "--tool apt tool: nothing removed" bash -c "test -f '$FAKE/apt/cmake' && test -f '$FAKE/dbs/catalog'"
world; run --yes --tool postgresql
check "--tool postgresql: refused" test "$RC" -eq 2
world; run --yes --tool rustc
check "--tool rustup toolchain: refused" test "$RC" -eq 2
world; run --yes --tool nonsense
check "--tool unknown name: refused" test "$RC" -eq 2

world; psql_fail_run() { touch "$FAKE/psql_fail"; run "$@"; }
psql_fail_run --check
check "psql failure: database reported unknown, not absent" has "[unknown] database" "$TMP/out"
check "psql failure: role reported unknown" has "[unknown] role" "$TMP/out"
check "psql failure: check is not clean" test "$RC" -eq 1
psql_fail_run --yes
check "psql failure: nothing dropped" no_psql_drop
check "psql failure: database left" db_exists catalog
rm -f "$FAKE/psql_fail"; rm -f "$FAKE/pg_up"; run --check
check "postgres down: database unknown" has "[unknown] database" "$TMP/out"

for bad in swrdb_aggr postgres template0 template1; do
  world; conf_set DB_NAME "$bad"; run --yes
  check "refuses DB_NAME=$bad: exit 1" test "$RC" -eq 1
  check "refuses DB_NAME=$bad: says protected" has "protected database" "$TMP/out"
  check "refuses DB_NAME=$bad: no psql call at all" bash -c "! grep -q '^psql' '$CALLS'"
  check "refuses DB_NAME=$bad: database kept" db_exists "$bad"
  conf_orig
done
world; conf_set DB_TEST_NAME swrdb_aggr; run --yes
check "refuses DB_TEST_NAME=swrdb_aggr" bash -c "[ '$RC' -eq 1 ] && grep -q 'protected database' '$TMP/out' && ! grep -q '^psql' '$CALLS' && test -f '$FAKE/dbs/swrdb_aggr'"
conf_orig
world; conf_set DB_TEST_NAME ''; run --yes
check "no DB_TEST_NAME: catalog_test left alone" bash -c "[ '$RC' -eq 0 ] && test -f '$FAKE/dbs/catalog_test'"
conf_orig
world; conf_set DB_ROLE postgres; run --yes
check "refuses DB_ROLE=postgres" bash -c "[ '$RC' -eq 1 ] && grep -q 'protected role' '$TMP/out' && ! grep -q '^psql' '$CALLS'"
world; conf_set DB_ROLE pg_monitor; run --yes
check "refuses a pg_ built-in role" bash -c "[ '$RC' -eq 1 ] && grep -q 'built-in role' '$TMP/out' && ! grep -q '^psql' '$CALLS'"
world; conf_set DB_NAME 'catalog; DROP DATABASE swrdb_aggr'; run --yes
check "refuses an injected DB_NAME" bash -c "[ '$RC' -eq 1 ] && ! grep -q '^psql' '$CALLS' && test -f '$FAKE/dbs/swrdb_aggr'"
conf_orig

world; rm -rf "$SECDIR"; mkdir -p "$TMP/elsewhere"; echo precious >"$TMP/elsewhere/DB.secrets"; ln -s "$TMP/elsewhere" "$SECDIR"; run --yes
check "symlinked secrets directory: target file untouched" test -f "$TMP/elsewhere/DB.secrets"
check "symlinked secrets directory: reported kept" has "[kept]    secrets" "$TMP/out"
world; rm -f "$SECRETS"; echo precious >"$TMP/elsewhere/DB.secrets"; ln -s "$TMP/elsewhere/DB.secrets" "$SECRETS"; run --yes
check "symlinked secrets file: target untouched" test -f "$TMP/elsewhere/DB.secrets"
world; conf_set SECRETS_FILE $OTHERSEC; run --yes
check "secrets path outside the expected one: other secret untouched" test -f "$OTHERSEC"
check "secrets path outside the expected one: reported kept" has "[kept]    secrets" "$TMP/out"
conf_orig
world; mkdir -p "$EXT/x"; echo precious >"$EXT/x/DB.secrets"; conf_set SECRETS_FILE $ETC/../../ext/x/DB.secrets; run --yes
check "traversal in SECRETS_FILE: file outside is untouched" test -f "$EXT/x/DB.secrets"
check "traversal in SECRETS_FILE: reported kept" has "[kept]    secrets" "$TMP/out"
conf_orig

world; rm -f "$ENVF"; run --yes
check "no env file: purge still completes" has "purged: verified" "$TMP/out"
world; mv "$ENVF" "$TMP/real.env"; ln -s "$TMP/real.env" "$ENVF"; run --yes
check "symlinked env file: target untouched" has "pw@" "$TMP/real.env"
check "symlinked env file: reported kept" has "[kept]    env-url" "$TMP/out"
rm -f "$ENVF"

world; mkdir -p "$TMP/scratch"; touch "$TMP/scratch/.catalog-scratch-home"; mkdir -p "$TMP/scratch/.cargo"; echo x >"$TMP/scratch/.cargo/f"
run --scratch-home "$TMP/scratch" --check
check "scratch check: exit 1 while present" test "$RC" -eq 1
check "scratch check: directory kept" test -d "$TMP/scratch"
runin "purge catalog" --scratch-home "$TMP/scratch"
check "scratch purge: exit 0 and gone" bash -c "[ '$RC' -eq 0 ] && ! test -e '$TMP/scratch'"
check "scratch purge: does not touch database or manifest" bash -c "test -f '$FAKE/dbs/catalog' && test -f '$MAN'"
run --scratch-home "$TMP/scratch" --yes
check "scratch purge again: already absent, exit 0" has "already absent" "$TMP/out"
mkdir -p "$TMP/nomarker"; echo keep >"$TMP/nomarker/f"; run --scratch-home "$TMP/nomarker" --yes
check "scratch without marker: refused" bash -c "[ '$RC' -eq 2 ] && test -f '$TMP/nomarker/f'"
run --scratch-home "$HOME" --yes
check "scratch = real home: refused" bash -c "[ '$RC' -eq 2 ] && test -d '$HOME/dev'"
run --scratch-home "$TMP" --yes
check "scratch = parent of real home: refused" bash -c "[ '$RC' -eq 2 ] && test -d '$HOME'"
run --scratch-home / --yes
check "scratch = /: refused" test "$RC" -eq 2
run --scratch-home "$R" --yes
check "scratch = scripts repo: refused" bash -c "[ '$RC' -eq 2 ] && test -d '$R/lib'"
run --scratch-home relative/dir --yes
check "scratch relative path: refused" test "$RC" -eq 2
mkdir -p "$TMP/target-real"; touch "$TMP/target-real/.catalog-scratch-home"; ln -s "$TMP/target-real" "$TMP/linkdir"
run --scratch-home "$TMP/linkdir" --yes
check "scratch symlink dir: target survives" test -d "$TMP/target-real"

echo
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

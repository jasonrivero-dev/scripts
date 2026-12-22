#!/usr/bin/env bash
# Tests install-prerequisites.sh with fake system tools on a private PATH. Never installs anything real.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; FAKE="$TMP/fake"; HOMEDIR="$TMP/home"; export BIN FAKE HOME="$HOMEDIR"
mkdir -p "$TMP/repo/lib" "$TMP/repo/catalog-server" "$BIN" "$FAKE/pkgs" "$FAKE/pkgver" "$FAKE/comp" "$FAKE/awszip/aws" "$HOMEDIR"
cp "$SRC/../lib/dev-log-lib" "$TMP/repo/lib/"
cp "$SRC/install-prerequisites.sh" "$SRC/prerequisites.conf" "$TMP/repo/catalog-server/"
S="$TMP/repo/catalog-server/install-prerequisites.sh"
for t in bash sh env id grep sed awk sort head tr cut printf cat dirname readlink mkdir rm mktemp date uname touch cp chmod ls wc stat; do
  ln -s "$(command -v "$t")" "$BIN/$t"
done

mk() { printf '#!/bin/sh\necho "%s"\n' "$2" >"$BIN/$1"; chmod +x "$BIN/$1"; }
fake() { cat >"$BIN/$1"; chmod +x "$BIN/$1"; }

fake sudo <<'X'
#!/bin/sh
echo "sudo $*" >>"$FAKE/calls.log"; exec "$@"
X
fake apt-get <<'X'
#!/bin/bash
echo "apt-get $*" >>"$FAKE/calls.log"
[ "$1" = update ] && exit 0
for p in "$@"; do case "$p" in -*|install|update) continue ;; esac
  touch "$FAKE/pkgs/$p"
  case "$p" in
    build-essential) printf '#!/bin/sh\necho "cc (Ubuntu 11.4.0-1) 11.4.0"\n' >"$BIN/cc"; chmod +x "$BIN/cc" ;;
    cmake) printf '#!/bin/sh\necho "cmake version 3.22.1"\n' >"$BIN/cmake"; chmod +x "$BIN/cmake" ;;
    pkg-config) printf '#!/bin/sh\necho 0.29.2\n' >"$BIN/pkg-config"; chmod +x "$BIN/pkg-config" ;;
    openssl) printf '#!/bin/sh\necho "OpenSSL 3.0.13 30 Jan 2024"\n' >"$BIN/openssl"; chmod +x "$BIN/openssl" ;;
    acl) printf '#!/bin/sh\necho "getfacl 2.3.1"\n' >"$BIN/getfacl"; chmod +x "$BIN/getfacl" ;;
    jq) printf '#!/bin/sh\necho "jq-1.7"\n' >"$BIN/jq"; chmod +x "$BIN/jq" ;;
    postgresql) echo "16+257" >"$FAKE/pkgver/postgresql"
      printf '#!/bin/sh\necho "psql (PostgreSQL) 16.4"\n' >"$BIN/psql"
      printf '#!/bin/sh\n[ -f "$FAKE/pg_up" ]\n' >"$BIN/pg_isready"; chmod +x "$BIN/psql" "$BIN/pg_isready" ;;
  esac
done
X
fake apt-cache <<'X'
#!/bin/sh
echo "  Candidate: $(cat "$FAKE/cand")"
X
fake dpkg-query <<'X'
#!/bin/bash
case "$*" in
  *'${Status}'*) [ -f "$FAKE/pkgs/${@: -1}" ] && printf 'install ok installed' || exit 1 ;;
  *'${Version}'*) cat "$FAKE/pkgver/${@: -1}" 2>/dev/null || exit 1 ;;
esac
X
fake systemctl <<'X'
#!/bin/sh
echo "systemctl $*" >>"$FAKE/calls.log"; touch "$FAKE/pg_up"
X
fake curl <<'X'
#!/bin/bash
echo "curl $*" >>"$FAKE/calls.log"
case "$*" in
  *rustup*)
    cat <<'R'
mkdir -p "$HOME/.cargo/bin"
cat >"$HOME/.cargo/bin/rustc" <<'E'
#!/bin/sh
echo "rustc 1.85.0 (abc 2025-01-01)"
E
cat >"$HOME/.cargo/bin/cargo" <<'E'
#!/bin/bash
echo "cargo $*" >>"$FAKE/calls.log"
case "$1" in
  --version) echo "cargo 1.85.0" ;;
  fmt) [ -f "$FAKE/comp/rustfmt" ] && echo "rustfmt 1.8.0-stable" || exit 1 ;;
  clippy) [ -f "$FAKE/comp/clippy" ] && echo "clippy 0.1.85" || exit 1 ;;
  deb) [ -f "$HOME/.cargo/bin/.cargo-deb" ] && echo "cargo-deb 3.7.0" || exit 1 ;;
  audit) [ -f "$HOME/.cargo/bin/.cargo-audit" ] && echo "cargo-audit-audit 0.21.2" || exit 1 ;;
  install) touch "$HOME/.cargo/bin/.$2"; [ "$2" = sqlx-cli ] && printf '#!/bin/sh\necho "sqlx-cli 0.8.2"\n' >"$HOME/.cargo/bin/sqlx"; [ -f "$HOME/.cargo/bin/sqlx" ] && chmod +x "$HOME/.cargo/bin/sqlx" ;;
esac
E
cat >"$HOME/.cargo/bin/rustup" <<'E'
#!/bin/bash
echo "rustup $*" >>"$FAKE/calls.log"
[ "$1 $2" = "component add" ] && touch "$FAKE/comp/$3"
exit 0
E
chmod +x "$HOME/.cargo/bin/"*
R
    ;;
  *) while [ "$#" -gt 0 ]; do [ "$1" = -o ] && : >"$2"; shift; done ;;
esac
X
fake unzip <<'X'
#!/bin/bash
echo "unzip $*" >>"$FAKE/calls.log"; cp -r "$FAKE/awszip/aws" "${@: -1}/"
X
printf '#!/bin/sh\nprintf "#!/bin/sh\\necho aws-cli/2.20.0 Python/3.12\\n" >"$BIN/aws"; chmod +x "$BIN/aws"\n' >"$FAKE/awszip/aws/install"
chmod +x "$FAKE/awszip/aws/install"
echo 16+257 >"$FAKE/cand"

export PATH="$BIN"
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }
reset_world() {
  local t
  for t in cc cmake pkg-config getfacl openssl jq psql pg_isready rustc cargo rustup sqlx aws; do rm -f "$BIN/$t"; done
  rm -rf "$FAKE/pkgs" "$FAKE/pkgver" "$FAKE/comp" "$HOMEDIR/.cargo" "$FAKE/pg_up" "$FAKE/calls.log"
  mkdir -p "$FAKE/pkgs" "$FAKE/pkgver" "$FAKE/comp"; echo 16+257 >"$FAKE/cand"
}

reset_world
run --check
check "empty machine, --check: exit 1" test "$RC" -eq 1
check "empty machine, --check: rustc missing" has "rustc: missing" "$TMP/out"
check "empty machine, --check: jq missing" has "jq: missing" "$TMP/out"
check "empty machine, --check: bootstrap missing" has "bootstrap packages missing: curl ca-certificates unzip" "$TMP/out"
check "empty machine, --check: no installs" bash -c "! test -f '$FAKE/calls.log'"

run
check "empty machine: exit 0" test "$RC" -eq 0
check "empty machine: jq installed through apt" grep -qE "apt-get install .* jq" "$FAKE/calls.log"
check "empty machine: every step created" bash -c "test \$(grep -c ': created' '$TMP/out') -ge 10"
check "empty machine: bootstrap installed" has "bootstrap packages: created (curl ca-certificates unzip)" "$TMP/out"
check "empty machine: no FAILED" hasnt "FAILED" "$TMP/out"
check "empty machine: rustfmt added" has "rustup component add rustfmt" "$FAKE/calls.log"
check "empty machine: sqlx-cli compiled with the features" has "cargo install sqlx-cli --no-default-features --features rustls,postgres" "$FAKE/calls.log"
check "empty machine: postgres started" has "systemctl enable --now postgresql" "$FAKE/calls.log"
check "empty machine: aws installed through sudo" has "aws/install --update" "$FAKE/calls.log"
check "summary table printed" has "REQUIREMENT" "$TMP/out"
check "summary ends with all created" bash -c "test \$(grep -cE ' (created|ok) ' '$TMP/out') -ge 12"

: >"$FAKE/calls.log"; run
check "second run: exit 0" test "$RC" -eq 0
check "second run: already ok everywhere" bash -c "test \$(grep -c 'already ok' '$TMP/out') -ge 13"
check "second run: nothing created" hasnt ": created" "$TMP/out"
check "second run: no install calls" bash -c "! grep -qE 'apt-get install|cargo install|rustup|systemctl' '$FAKE/calls.log'"

mk cmake "cmake version 3.10.2"
: >"$FAKE/calls.log"; run --only cmake
check "old cmake: reinstalled by apt" has "apt-get install" "$FAKE/calls.log"
check "old cmake: now created at 3.22.1" has "cmake: created (have 3.22.1)" "$TMP/out"

reset_world; echo 13+1 >"$FAKE/cand"
run --only postgresql-server
check "old postgres candidate: exit 1" test "$RC" -eq 1
check "old postgres candidate: reason shown" has "older than 14.0 on this machine" "$TMP/out"
check "old postgres candidate: no postgresql install" bash -c "! grep -q 'install' '$FAKE/calls.log' 2>/dev/null"
check "old postgres candidate: FAILED row" has "FAILED" "$TMP/out"

run --only nothing-like-this
check "unknown --only: exit 2" test "$RC" -eq 2

run --bogus
check "unknown option: exit 2" test "$RC" -eq 2

run --help
check "help: exit 0" test "$RC" -eq 0
check "help lists requirement names" has "postgresql-server" "$TMP/out"

cp "$TMP/repo/catalog-server/prerequisites.conf" "$TMP/conf.bak"
echo "REQ=x||true|magic|" >>"$TMP/repo/catalog-server/prerequisites.conf"
run --check
check "unknown method rejected" has "unknown install method 'magic'" "$TMP/out"
cp "$TMP/conf.bak" "$TMP/repo/catalog-server/prerequisites.conf"
echo "WHATEVER=1" >>"$TMP/repo/catalog-server/prerequisites.conf"
run --check
check "unknown key rejected" has "unknown key" "$TMP/out"
cp "$TMP/conf.bak" "$TMP/repo/catalog-server/prerequisites.conf"

MAN="$TMP/repo/novhub-local-stack/.state/catalog-install/manifest.tsv"
reset_world; rm -rf "$TMP/repo/novhub-local-stack"
run
check "manifest: created by the first run" test -f "$MAN"
check "manifest: mode 600" test "$(stat -c %a "$MAN")" = 600
check "manifest: directory mode 700" test "$(stat -c %a "$(dirname "$MAN")")" = 700
for row in "apt	curl" "apt	unzip" "apt	build-essential" "apt	cmake" "apt	acl" "apt	jq" "apt	postgresql" "rustup	$HOMEDIR" "rustup-component	rustfmt" "rustup-component	clippy" "cargo	sqlx-cli" "cargo	cargo-deb" "cargo	cargo-audit" "awscli	/usr/local/aws-cli" "service	postgresql"; do
  check "manifest records: ${row//$'\t'/ }" grep -qxF "$row" "$MAN"
done
check "manifest: a tool that was already ok is not recorded (cargo)" bash -c "! grep -qx 'rustup-component	cargo' '$MAN'"
LINES="$(wc -l <"$MAN")"
run
check "manifest: second run adds nothing" test "$(wc -l <"$MAN")" = "$LINES"

reset_world; rm -rf "$TMP/repo/novhub-local-stack"
mk cc "cc (Ubuntu 11.4.0-1) 11.4.0"; mk cmake "cmake version 3.22.1"; mk pkg-config 0.29.2; mk getfacl "getfacl 2.3.1"; mk openssl "OpenSSL 3.0.13 30 Jan 2024"; mk jq "jq-1.7"
mk psql "psql (PostgreSQL) 16.4"; printf '#!/bin/sh\ntrue\n' >"$BIN/pg_isready"; chmod +x "$BIN/pg_isready"
mk aws "aws-cli/2.20.0 Python/3.12"; echo 16+257 >"$FAKE/pkgver/postgresql"
touch "$FAKE/pkgs/curl" "$FAKE/pkgs/ca-certificates" "$FAKE/pkgs/unzip"
mkdir -p "$HOMEDIR/.cargo/bin"
printf '#!/bin/sh\necho "rustc 1.90.0"\n' >"$HOMEDIR/.cargo/bin/rustc"
printf '#!/bin/bash\ncase "$1" in --version) echo "cargo 1.90.0" ;; fmt) echo "rustfmt 1.8.0" ;; clippy) echo "clippy 0.1.90" ;; deb) echo "cargo-deb 3.7.0" ;; audit) echo "cargo-audit-audit 0.21.2" ;; esac\n' >"$HOMEDIR/.cargo/bin/cargo"
printf '#!/bin/sh\necho "sqlx-cli 0.8.2"\n' >"$HOMEDIR/.cargo/bin/sqlx"; chmod +x "$HOMEDIR/.cargo/bin/"*
run
check "everything pre-installed: exit 0" test "$RC" -eq 0
check "everything pre-installed: nothing created" hasnt ": created" "$TMP/out"
check "everything pre-installed: no manifest" bash -c "! test -e '$MAN'"
rm -rf "$HOMEDIR/.cargo"

SCR="$TMP/scratch"
reset_world; rm -rf "$TMP/repo/novhub-local-stack" "$SCR"
mk cc "cc (Ubuntu 11.4.0-1) 11.4.0"; mk cmake "cmake version 3.22.1"; mk pkg-config 0.29.2; mk getfacl "getfacl 2.3.1"; mk openssl "OpenSSL 3.0.13 30 Jan 2024"; mk jq "jq-1.7"
mk psql "psql (PostgreSQL) 16.4"; printf '#!/bin/sh\ntrue\n' >"$BIN/pg_isready"; chmod +x "$BIN/pg_isready"
mk aws "aws-cli/2.20.0 Python/3.12"; echo 16+257 >"$FAKE/pkgver/postgresql"
run --scratch-home "$SCR"
check "scratch: exit 0" test "$RC" -eq 0
check "scratch: marker file created" test -f "$SCR/.catalog-scratch-home"
check "scratch: directory mode 700" test "$(stat -c %a "$SCR")" = 700
check "scratch: rustc installed in the scratch home" test -x "$SCR/.cargo/bin/rustc"
check "scratch: sqlx-cli installed in the scratch home" test -x "$SCR/.cargo/bin/sqlx"
check "scratch: the real home got no .cargo" bash -c "! test -e '$HOMEDIR/.cargo'"
check "scratch: manifest is inside the scratch home" grep -qxF "cargo	sqlx-cli" "$SCR/.catalog-install/manifest.tsv"
check "scratch: the real manifest is not written" bash -c "! test -e '$MAN'"
check "scratch: bootstrap left alone" has "system-wide, not touched in scratch mode" "$TMP/out"
check "scratch: no apt call at all" bash -c "! grep -q apt-get '$FAKE/calls.log' 2>/dev/null"

run --scratch-home "$SCR"
check "scratch second run: already ok" hasnt ": created" "$TMP/out"

rm -f "$BIN/cmake"; rm -rf "$SCR"
run --scratch-home "$SCR"
check "scratch with a missing system tool: skipped, not installed" has "cmake: skipped, system-wide and missing" "$TMP/out"
check "scratch with a missing system tool: still exit 0" test "$RC" -eq 0
check "scratch with a missing system tool: apt not called" bash -c "! grep -q 'apt-get install' '$FAKE/calls.log' 2>/dev/null"

run --scratch-home "$HOMEDIR"
check "scratch refuses the real home" has "refusing --scratch-home" "$TMP/out"
check "scratch refuses the real home: exit 2" test "$RC" -eq 2
run --scratch-home "$HOMEDIR/.."
check "scratch refuses a parent of the real home" has "refusing --scratch-home" "$TMP/out"
run --scratch-home relative/dir
check "scratch refuses a relative path" has "needs an absolute path" "$TMP/out"
mkdir -p "$TMP/foreign"; echo x >"$TMP/foreign/file"
run --scratch-home "$TMP/foreign"
check "scratch refuses a directory it did not create" has "was not created by this script" "$TMP/out"
check "scratch refusal leaves the directory alone" test -f "$TMP/foreign/file"

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]

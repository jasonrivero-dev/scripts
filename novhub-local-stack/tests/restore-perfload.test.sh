#!/usr/bin/env bash
# Tests restore-perfload.sh against a throwaway git repository. Never touches the real opensearch-ingester.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../restore-perfload.sh"
FAILS=0
PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
REPO="$TMP/repo"; mkdir -p "$REPO/cmd/ingester"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
git -C "$REPO" init -q
echo 'package main' >"$REPO/cmd/ingester/main.go"
git -C "$REPO" add . && git -C "$REPO" commit -q -m base
export INGESTER_REPO="$REPO"

check "no stash holds the file: fails" bash -c "! $SCRIPT >/dev/null 2>&1"
mkdir -p "$REPO/cmd/perfload"; printf 'package main\n// perfload\n' >"$REPO/cmd/perfload/main.go"
git -C "$REPO" stash push -q -u -m sweep
check "stash -u removed the file" test ! -e "$REPO/cmd/perfload/main.go"
"$SCRIPT" >"$TMP/out1" 2>&1
check "first run creates the file" has "created:" "$TMP/out1"
check "content restored" has "// perfload" "$REPO/cmd/perfload/main.go"
check "stash is kept" bash -c "git -C '$REPO' stash list | grep -q sweep"
"$SCRIPT" >"$TMP/out2" 2>&1
check "second run reports already exists" has "already exists:" "$TMP/out2"
check "file stays untracked" bash -c "git -C '$REPO' status --short | grep -q '^?? cmd/perfload'"

echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

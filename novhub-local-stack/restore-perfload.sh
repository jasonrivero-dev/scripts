#!/usr/bin/env bash
set -euo pipefail

PERFLOAD_PATH="cmd/perfload/main.go"

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: restore-perfload.sh

HUB-106: cloud-ingest.sh runs 'go run ./cmd/perfload' in the opensearch-ingester
checkout (INGESTER_REPO, default ~/dev/opensearch-ingester). perfload was never
committed; when a 'git stash -u' swept it away the checkout lost it. This script
writes ${PERFLOAD_PATH} back from the newest stash that holds it, as a plain
untracked file. It prints 'already exists' when the file is present, never runs
'git stash pop', and changes nothing else in the repository.
USAGE
  exit 0
fi

INGESTER_REPO="${INGESTER_REPO:-$HOME/dev/opensearch-ingester}"
TARGET="$INGESTER_REPO/$PERFLOAD_PATH"
log() { echo "[$(date +%H:%M:%S)] [log] $*"; }
fail() { echo "[$(date +%H:%M:%S)] [error] $*" >&2; exit 1; }

[ -d "$INGESTER_REPO/.git" ] || fail "not a git checkout: $INGESTER_REPO"
if [ -s "$TARGET" ]; then
  log "already exists: $TARGET"
  exit 0
fi

SOURCE_REF=""
while read -r ref; do
  if git -C "$INGESTER_REPO" cat-file -e "${ref}^3:${PERFLOAD_PATH}" 2>/dev/null; then
    SOURCE_REF="$ref"
    break
  fi
done < <(git -C "$INGESTER_REPO" stash list --format=%gd)
[ -n "$SOURCE_REF" ] || fail "no stash in $INGESTER_REPO holds $PERFLOAD_PATH"

mkdir -p "$(dirname "$TARGET")"
git -C "$INGESTER_REPO" show "${SOURCE_REF}^3:${PERFLOAD_PATH}" >"$TARGET"
grep -q '^package main' "$TARGET" || fail "restored file does not look like perfload: $TARGET"
log "created: $TARGET (from ${SOURCE_REF})"

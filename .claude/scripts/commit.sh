#!/usr/bin/env bash
# Commits whatever is currently staged. The agent stages files and hands this script to the
# owner to run — it never runs `git commit` or `git push` itself.
set -euo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<USAGE
Usage: $(basename "$0") "<commit message>"

Commits whatever is currently staged, with the given message. Never pushes.
Idempotent: nothing staged prints "already ..." and exits 0; a real commit
prints "created: <short sha>" after verifying nothing is left staged.
USAGE
  exit 0
fi

if [ $# -lt 1 ] || [ -z "$1" ]; then
  echo "Usage: $(basename "$0") \"<commit message>\"" >&2
  exit 1
fi

if git diff --cached --quiet; then
  echo "already up to date: nothing staged to commit"
  exit 0
fi

echo "Commit message:"
echo "  $1"
git commit -m "$1"

if ! git diff --cached --quiet; then
  echo "commit verification failed: files still staged after commit" >&2
  exit 1
fi
echo "created: $(git rev-parse --short HEAD)"

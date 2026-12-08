#!/usr/bin/env bash
# Commits the catalog-server work as three commits on the current branch; stages the files of each commit first.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../../catalog-server" && pwd)"

SUBJECT_SYNC="feat(sync): sync three index sources and the artifact buckets into the catalog"
SUBJECT_PACKAGE="feat(package): add the systemd timer, service and deb packaging for catalog-sync"
SUBJECT_TEMPLATE="chore(repo): adopt the PIV template"
PATHS_SYNC=(crates Cargo.toml Cargo.lock README.md config migrations docs)
PATHS_PACKAGE=(package)
PATHS_TEMPLATE=(.ai-template .claude .gitattributes .gitignore CLAUDE.md templates)

git_repo() { git -C "$REPO_DIR" "$@"; }

commit_unit() {
  local subject="$1"; shift
  if git_repo log --format=%s | grep -Fxq -- "$subject"; then
    echo "already committed: $subject"
    return 0
  fi
  git_repo add -A -- "$@"
  if git_repo diff --cached --quiet; then
    echo "nothing staged for: $subject" >&2
    return 1
  fi
  git_repo commit -q -m "$subject"
  echo "created: $(git_repo log -1 --format='%h %s')"
}

BRANCH="$(git_repo symbolic-ref --short HEAD)"
case "$BRANCH" in
  main|master)
    echo "refusing: current branch is $BRANCH; check out the feature branch first" >&2
    exit 1
    ;;
esac
echo "branch: $BRANCH"
commit_unit "$SUBJECT_SYNC" "${PATHS_SYNC[@]}"
commit_unit "$SUBJECT_PACKAGE" "${PATHS_PACKAGE[@]}"
commit_unit "$SUBJECT_TEMPLATE" "${PATHS_TEMPLATE[@]}"
git_repo log --oneline -4
git_repo status --short

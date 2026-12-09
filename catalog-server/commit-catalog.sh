#!/usr/bin/env bash
# Commits the catalog-server work as separate commits on the current branch; stages the files of each commit first.

set -euo pipefail

case "${1:-}" in
  -h|--help)
    cat <<'USAGE'
Usage: commit-catalog.sh

Commits the catalog-server repository work as separate commits on its current branch, staging the files of each commit first.
A commit whose subject already exists is skipped with "already committed"; nothing is pushed; main and master are refused.
USAGE
    exit 0 ;;
  "") ;;
  *) echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../../catalog-server" && pwd)"

SUBJECT_SYNC="feat(sync): sync three index sources and the artifact buckets into the catalog"
SUBJECT_PACKAGE="feat(package): add the systemd timer, service and deb packaging for catalog-sync"
SUBJECT_TEMPLATE="chore(repo): adopt the PIV template"
SUBJECT_LOG_DOCS="docs(sync): add the PRD and TRD for the daily log file and the extends rate"
SUBJECT_LOG_RULE="chore(repo): allow dependency updates and unsafe until a better method is found"
SUBJECT_LOG="feat(sync): write one log file per day and log the extends rate per stage"
SUBJECT_ROBOT_DOCS="docs(robots): add the PRD and TRD for robot installed data ingestion and the read API PRD on hold"
SUBJECT_ROBOT="feat(sync): read robot installed data from the robot buckets, store snapshots with history and map robots to bundles with views"
PATHS_SYNC=(crates Cargo.toml Cargo.lock README.md config migrations docs)
PATHS_PACKAGE=(package)
PATHS_TEMPLATE=(.ai-template .claude .gitattributes .gitignore CLAUDE.md templates)
PATHS_LOG_DOCS=(projects)
PATHS_LOG_RULE=(CLAUDE.md)
PATHS_LOG=(crates Cargo.toml Cargo.lock README.md config migrations package audit-accepted.txt)
PATHS_ROBOT_DOCS=(projects)
PATHS_ROBOT=(crates Cargo.toml Cargo.lock README.md config migrations package CLAUDE.md audit-accepted.txt)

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
commit_unit "$SUBJECT_LOG_DOCS" "${PATHS_LOG_DOCS[@]}"
commit_unit "$SUBJECT_LOG_RULE" "${PATHS_LOG_RULE[@]}"
commit_unit "$SUBJECT_LOG" "${PATHS_LOG[@]}"
commit_unit "$SUBJECT_ROBOT_DOCS" "${PATHS_ROBOT_DOCS[@]}"
commit_unit "$SUBJECT_ROBOT" "${PATHS_ROBOT[@]}"
git_repo log --oneline -7
git_repo status --short

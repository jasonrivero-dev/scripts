#!/usr/bin/env bash
# Splits one long branch into stacked draft pull requests, one per PART row of stacked-prs.conf, without changing a commit.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/../../lib/dev-log-lib"
source "$SCRIPT_DIR/lib/stack-state.sh"
source "$SCRIPT_DIR/lib/stack-change.sh"

CONF="$SCRIPT_DIR/stacked-prs.conf"
TEXT_DIR="$SCRIPT_DIR/stacked-prs"
PROG="$0"
EXIT_FAIL=1; EXIT_USAGE=2; EXIT_STOP=3
ONLY_PART=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") check | create | next | login
       $(basename "$0") text [--part N]
       $(basename "$0") -h | --help

Splits a long branch into stacked draft pull requests. Repository, commits, branches and titles are in stacked-prs.conf, the texts in
stacked-prs/. Each part is a branch at an existing commit; its pull request has the part before it as base. No commit is made or moved,
nothing is merged, deleted, force-pushed or marked as ready. A branch or pull request that is not as expected stops the script.

  check    lists what exists and what is missing on GitHub; changes nothing
  text     prints the text of each pull request; needs no GitHub login
  create   checks, shows the plan, asks once, then pushes the missing branches and opens or corrects the pull requests
  next     after a part is merged on GitHub: points the pull request of the following part at the main branch
  login    logs in to GitHub

Exit codes: 0 all in place or done, 1 something is missing or failed, 2 wrong command or option, 3 stopped: not as expected.
USAGE
}

cmd_text() {
  local i
  for i in "${!COMMITS[@]}"; do
    [ -z "$ONLY_PART" ] || [ "$ONLY_PART" -eq $((i + 1)) ] || continue
    printf '===== %s\n\n%s\n\n' "${TITLES[i]}" "$(render "$i")"
  done
}

main() {
  local cmd=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --part) [ "$#" -ge 2 ] && [[ "$2" =~ ^[1-9][0-9]?$ ]] || { error "--part needs the number of a part"; exit "$EXIT_USAGE"; }; ONLY_PART="$2"; shift 2 ;;
      -*) error "unknown option: $1"; exit "$EXIT_USAGE" ;;
      *) [ -z "$cmd" ] || { error "one command only: $cmd and $1 were given"; exit "$EXIT_USAGE"; }; cmd="$1"; shift ;;
    esac
  done
  case "$cmd" in check|create|next|login|text) ;; "") usage >&2; exit "$EXIT_USAGE" ;; *) error "unknown command: $cmd (see --help)"; exit "$EXIT_USAGE" ;; esac
  [ -z "$ONLY_PART" ] || [ "$cmd" = text ] || { error "--part is only for text"; exit "$EXIT_USAGE"; }
  load_conf
  [ -z "$ONLY_PART" ] || [ "$ONLY_PART" -le "$N" ] || { error "--part: there are $N parts"; exit "$EXIT_USAGE"; }
  TMP="$(mktemp -d)" || exit "$EXIT_FAIL"
  trap 'rm -rf "${TMP:?}"' EXIT
  trap 'exit 130' INT TERM
  case "$cmd" in
    login) gh auth login --hostname github.com ;;
    *) "cmd_$cmd" ;;
  esac
  exit $?
}

main "$@"

# shellcheck shell=bash
# create and next of stacked-prs.sh: the only code that changes GitHub. It pushes missing branches, opens drafts and edits base, title and text.

plan_line() { # $1 = "<kind> <part>"
  local kind="${1% *}" i="${1#* }"
  case "$kind" in
    push) echo "$(label "$i"): push the new branch ${BRANCHES[i]} at ${COMMITS[i]:0:7}" ;;
    open) echo "$(label "$i"): open a draft pull request \"${TITLES[i]}\"" ;;
    base) echo "$(label "$i"): change the base of pull request ${PR_NUM[i]} from ${PR_BASE[i]} to ${BRANCHES[i - 1]}" ;;
    text) echo "$(label "$i"): replace the title and text of pull request ${PR_NUM[i]}" ;;
  esac
}

push_part() {
  local i="$1" got
  git_repo push -q "$REMOTE" "${COMMITS[i]}:refs/heads/${BRANCHES[i]}" || { error "$(label "$i"): the branch could not be pushed"; return 1; }
  got="$(git_repo ls-remote --heads "$REMOTE" "refs/heads/${BRANCHES[i]}" | cut -f1)"
  [ "$got" = "${COMMITS[i]}" ] || { error "$(label "$i"): the branch is at '${got:0:7}' after the push, expected ${COMMITS[i]:0:7}"; return 1; }
  log "created: branch ${BRANCHES[i]}"
}

open_part() {
  local i="$1" base="$MAIN" reply
  [ "$i" -eq 0 ] || base="${BRANCHES[i - 1]}"
  render "$i" >"$TMP/body"
  reply="$(gh_api --method POST "repos/$REPO/pulls" -f "title=${TITLES[i]}" -f "head=${BRANCHES[i]}" -f "base=$base" -F "body=@$TMP/body" -F draft=true --jq '[.number, .html_url] | join("|")')" \
    && [[ "$reply" =~ ^[0-9]+\|https?:// ]] || { error "$(label "$i"): the pull request could not be opened"; return 1; }
  PR_NUM[i]="${reply%%|*}"; PR_URL[i]="${reply#*|}"
  log "created: pull request ${PR_NUM[i]} (${PR_URL[i]})"
}

set_base() { # $1 = part, $2 = base
  local got
  got="$(gh_api --method PATCH "repos/$REPO/pulls/${PR_NUM[$1]}" -f "base=$2" --jq .base.ref)" && [ "$got" = "$2" ] || { error "$(label "$1"): the base of pull request ${PR_NUM[$1]} could not be changed"; return 1; }
  PR_BASE[$1]="$2"
  log "created: base $2 for pull request ${PR_NUM[$1]} (${PR_URL[$1]})"
}

set_text() {
  local i="$1"
  render "$i" >"$TMP/body"
  gh_api --method PATCH "repos/$REPO/pulls/${PR_NUM[i]}" -f "title=${TITLES[i]}" -F "body=@$TMP/body" --silent || { error "$(label "$i"): the text of pull request ${PR_NUM[i]} could not be changed"; return 1; }
  log "created: title and text of pull request ${PR_NUM[i]} (${PR_URL[i]})"
}

again() { error "create: stopped; run $PROG create again, it goes on from here"; return "$EXIT_FAIL"; }

cmd_create() {
  local t i answer="" mine=()
  load_all || return "$EXIT_STOP"
  report_all >"$TMP/report" 2>&1
  [ "$STOPS" -eq 0 ] || { cat "$TMP/report" >&2; error "create: $STOPS thing(s) are not as expected; nothing was changed"; return "$EXIT_STOP"; }
  for t in ${TODO[@]+"${TODO[@]}"}; do [ "${t% *}" = next ] || mine+=("$t"); done
  [ "${#mine[@]}" -gt 0 ] || { log "create: already done, nothing to change"; return 0; }
  echo; echo "Plan for $REPO, as $LOGIN:"
  for t in "${mine[@]}"; do echo "  $(plan_line "$t")"; done
  echo "Nothing is merged, deleted or marked as ready."
  printf 'Type yes to go on: '; read -r answer || true
  [ "$answer" = yes ] || { warn "create: not confirmed, nothing was changed"; return "$EXIT_FAIL"; }
  for t in "${mine[@]}"; do
    i="${t#* }"
    case "${t% *}" in
      push) push_part "$i" || { again; return; } ;;
      open) open_part "$i" || { again; return; } ;;
      base) set_base "$i" "${BRANCHES[i - 1]}" || { again; return; } ;;
    esac
  done
  load_remote || { again; return; }
  for i in "${!COMMITS[@]}"; do
    [ "${PR_STATE[i]}" != open ] || text_ok "$i" || set_text "$i" || { again; return; }
  done
  log "== check"
  cmd_check
}

cmd_next() { # the first part whose predecessor is merged and whose base is not MAIN yet
  local i
  load_all || return "$EXIT_STOP"
  for ((i = 0; i < N; i++)); do
    TODO=(); STOPS=0
    report_part "$i"
    [ "$STOPS" -eq 0 ] || { error "next: nothing was changed"; return "$EXIT_STOP"; }
    if [ "${PR_STATE[i]}" != merged ]; then
      case " ${TODO[*]-} " in
        *" next $i "*) set_base "$i" "$MAIN" || return "$EXIT_FAIL"; log "next: $(label "$i") is ready for its review and merge"; return 0 ;;
        *" push $i "*|*" open $i "*) error "next: $(label "$i") does not exist yet: run $PROG create; nothing was changed"; return "$EXIT_FAIL" ;;
      esac
      warn "next: $(label "$i") is not merged yet; nothing was changed"; return "$EXIT_FAIL"
    fi
  done
  log "next: already done, all $N parts are merged"
}

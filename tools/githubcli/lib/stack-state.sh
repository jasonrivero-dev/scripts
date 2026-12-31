# shellcheck shell=bash
# Settings, state of branches and pull requests, and the report of stacked-prs.sh. Nothing here changes anything.

SETTING_KEYS=(REPO REPO_DIR REMOTE MAIN START)
COMMITS=(); FILES=(); BRANCHES=(); TITLES=(); DOCS=(); N=0
REMOTE_SHA=(); PR_NUM=(); PR_STATE=(); PR_BASE=(); PR_URL=(); PR_AUTHOR=(); PR_DRAFT=(); PR_OPEN=(); IN_MAIN=()
TODO=(); STOPS=0; LOGIN=""

git_repo() { git -C "$REPO_DIR" "$@"; }
gh_api() { env -u GH_FORCE_TTY -u CLICOLOR_FORCE NO_COLOR=1 gh api "$@"; }

load_conf() {
  local line key val k c f b t d
  [ -f "$CONF" ] || { error "missing $CONF"; exit "$EXIT_FAIL"; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    if [ "$key" = PART ]; then
      IFS='|' read -r c f b t d <<<"$val"
      [ -n "$c" ] && [ -n "$f" ] && [ -n "$b" ] && [ -n "$t" ] || { error "$(basename "$CONF"): PART row needs a commit, files, a branch and a title: $val"; exit "$EXIT_FAIL"; }
      COMMITS+=("$c"); FILES+=("$f"); BRANCHES+=("$b"); TITLES+=("$t"); DOCS+=("$d"); continue
    fi
    case " ${SETTING_KEYS[*]} " in *" $key "*) printf -v "$key" '%s' "${val/#\$HOME/$HOME}" ;; *) error "$(basename "$CONF"): unknown key $key"; exit "$EXIT_FAIL" ;; esac
  done <"$CONF"
  for k in "${SETTING_KEYS[@]}"; do [ -n "${!k:-}" ] || { error "$(basename "$CONF"): $k is missing"; exit "$EXIT_FAIL"; }; done
  N=${#COMMITS[@]}
  [ "$N" -gt 1 ] || { error "$(basename "$CONF"): two PART rows or more are needed"; exit "$EXIT_FAIL"; }
}

last() { [ "$1" -eq $((N - 1)) ]; }
text_file() { printf '%s/part-%02d.md' "$TEXT_DIR" $(($1 + 1)); }
label() { printf 'part %s/%s' $(($1 + 1)) "$N"; }

resolve_last() { # the last part follows its branch in the checkout
  [ "${COMMITS[N - 1]}" = - ] || return 0
  COMMITS[N - 1]="$(git_repo rev-parse --verify -q "refs/heads/${BRANCHES[N - 1]}^{commit}")" || { error "the branch ${BRANCHES[N - 1]} is not in $REPO_DIR"; return 1; }
}

check_cuts() { # local only: every commit is there, follows the one before it and changes the expected number of files
  local i prev="$START" got bad=0
  for i in "${!COMMITS[@]}"; do
    [ -s "$(text_file "$i")" ] || { error "$(label "$i"): no text in $(text_file "$i")"; bad=1; }
    if ! git_repo cat-file -e "${COMMITS[i]}^{commit}" 2>/dev/null; then error "$(label "$i"): commit ${COMMITS[i]} is not in $REPO_DIR"; return 1; fi
    if ! git_repo merge-base --is-ancestor "$prev" "${COMMITS[i]}"; then error "$(label "$i"): ${COMMITS[i]:0:7} does not come after ${prev:0:7}"; bad=1; fi
    got="$(git_repo diff --name-only -M "$prev" "${COMMITS[i]}" | wc -l)"
    if [ "${FILES[i]}" = - ]; then FILES[i]="$got"; elif [ "$got" -ne "${FILES[i]}" ]; then error "$(label "$i"): $got changed files, expected ${FILES[i]}"; bad=1; fi
    prev="${COMMITS[i]}"
  done
  return "$bad"
}

main_has() { # is commit $1 part of MAIN on GitHub
  local s
  s="$(gh_api "repos/$REPO/compare/$1...$MAIN" --jq .status)" || return 2
  [ "$s" = ahead ] || [ "$s" = identical ]
}

load_remote() { # branches and pull requests on GitHub, read only
  local url i row refs rc
  url="$(git_repo remote get-url "$REMOTE" 2>/dev/null)"
  case "${url%.git}" in *[:/]"$REPO") ;; *) error "$REPO_DIR: $REMOTE is '$url', expected $REPO"; return 1 ;; esac
  LOGIN="$(gh_api user --jq .login 2>/dev/null)" && [ -n "$LOGIN" ] || { error "no GitHub login: run $PROG login"; return 1; }
  refs="$(git_repo ls-remote --heads "$REMOTE")" || { error "cannot read the branches of $REPO"; return 1; }
  gh_api --paginate "repos/$REPO/pulls?state=all&per_page=100" >"$TMP/pages.json" && jq -s 'add // []' "$TMP/pages.json" >"$TMP/prs.json" || { error "cannot read the pull requests of $REPO"; return 1; }
  for i in "${!COMMITS[@]}"; do
    REMOTE_SHA[i]="$(awk -v r="refs/heads/${BRANCHES[i]}" '$2 == r { print $1 }' <<<"$refs")"
    row="$(jq -r --arg b "${BRANCHES[i]}" --arg r "$REPO" '
      [.[] | select(.head.ref == $b and .head.repo.full_name == $r) | .s = (if .merged_at then "merged" else .state end)] as $a
      | ([$a[] | select(.s == "open")] | length) as $o
      | ([$a[] | select(.s == "open")] + [$a[] | select(.s == "merged")] + $a)[0] // empty
      | [.number, .s, .base.ref, .html_url, .user.login, .draft, $o] | join("|")' "$TMP/prs.json")" || return 1
    IFS='|' read -r PR_NUM[i] PR_STATE[i] PR_BASE[i] PR_URL[i] PR_AUTHOR[i] PR_DRAFT[i] PR_OPEN[i] <<<"$row"
    IN_MAIN[i]=0
    if [ "${PR_STATE[i]}" = merged ]; then
      rc=0; main_has "${COMMITS[i]}" || rc=$?
      [ "$rc" -ne 2 ] || { error "cannot compare $MAIN with ${COMMITS[i]:0:7}"; return 1; }
      [ "$rc" -ne 0 ] || IN_MAIN[i]=1
    fi
  done
  rc=0; main_has "$START" || rc=$?
  [ "$rc" -eq 0 ] || { error "$MAIN on GitHub does not contain ${START:0:7}, where part 1 starts"; return 1; }
}

pr_field() { jq -r --argjson n "$1" --arg f "$2" '.[] | select(.number == $n) | .[$f] // ""' "$TMP/prs.json" | tr -d '\r'; }

part_link() { # text that names part $1 with its link
  if [ -n "${PR_NUM[$1]:-}" ]; then printf '[part %s](%s)' $(($1 + 1)) "${PR_URL[$1]}"; else printf 'part %s (not open yet)' $(($1 + 1)); fi
}

render() { # $1 = part; the full text of its pull request
  local i="$1" d
  cat "$(text_file "$i")"
  if [ -n "${DOCS[i]}" ]; then
    printf '\nDocuments:\n'
    for d in ${DOCS[i]//,/ }; do printf -- '- `%s`\n' "$d"; done
  fi
  if [ "$i" -eq 0 ]; then printf '\nPart 1 of %s; compare with `%s`.\n\n' "$N" "$MAIN"
  else printf '\nPart %s of %s; compare with part %s.\n\n- Previous: %s\n' $((i + 1)) "$N" "$i" "$(part_link $((i - 1)))"; fi
  last "$i" || printf -- '- Next: %s\n' "$(part_link $((i + 1)))"
  printf '\nMerge the parts in order, with "Create a merge commit". A squash or rebase merge breaks the parts that follow.\n'
}

text_ok() { [ "$(pr_field "${PR_NUM[$1]}" title)" = "${TITLES[$1]}" ] && [ "$(pr_field "${PR_NUM[$1]}" body)" = "$(render "$1")" ]; }

stop() { error "  stop: $*"; STOPS=$((STOPS + 1)); }
have() { log "  already: $*"; }
miss() { warn "  missing: $2"; TODO+=("$1"); }

report_pr() { # $1 = part with an open pull request: base, title and text
  local i="$1" before="$MAIN" want pr="pull request ${PR_NUM[$1]} (${PR_URL[$1]})" kind=open
  [ "${PR_AUTHOR[i]}" = "$LOGIN" ] || { stop "$pr belongs to ${PR_AUTHOR[i]}, not to $LOGIN"; return; }
  [ "${PR_OPEN[i]}" -eq 1 ] || { stop "${PR_OPEN[i]} open pull requests use the branch ${BRANCHES[i]}"; return; }
  [ "$i" -eq 0 ] || before="${BRANCHES[i - 1]}"
  want="$before"
  if [ "$i" -gt 0 ] && [ "${PR_STATE[i - 1]}" = merged ]; then want="$MAIN"; fi
  [ "${PR_DRAFT[i]}" != true ] || kind=draft
  have "$pr, $kind"
  if [ "${PR_BASE[i]}" = "$want" ]; then have "base $want"
  elif [ "$want" = "$MAIN" ] && [ "${PR_BASE[i]}" = "$before" ]; then miss "next $i" "base $MAIN (part $i is merged: run $PROG next)"
  elif last "$i" && [ "${PR_BASE[i]}" = "$MAIN" ]; then miss "base $i" "base $want (now $MAIN)"
  else stop "$pr has the base ${PR_BASE[i]}, expected $want"; return; fi
  if text_ok "$i"; then have "title and text"; else miss "text $i" "title and text as in the settings"; fi
}

report_part() { # $1 = part; prints what exists and what is missing, fills TODO and STOPS
  local i="$1"
  log "$(label "$i"): ${TITLES[i]} (commit ${COMMITS[i]:0:7}, ${FILES[i]} files)"
  if [ "${PR_STATE[i]}" = merged ]; then
    if [ "${PR_BASE[i]}" != "$MAIN" ]; then stop "pull request ${PR_NUM[i]} was merged into ${PR_BASE[i]}, not into $MAIN"
    elif [ "${IN_MAIN[i]}" -eq 0 ]; then stop "pull request ${PR_NUM[i]} is merged but $MAIN lacks commit ${COMMITS[i]:0:7}: it was a squash or rebase merge, and the parts that follow no longer fit"
    else have "merged into $MAIN"; fi
    return
  fi
  if [ -z "${REMOTE_SHA[i]}" ]; then miss "push $i" "branch ${BRANCHES[i]}"
  elif [ "${REMOTE_SHA[i]}" = "${COMMITS[i]}" ]; then have "branch ${BRANCHES[i]}"
  elif last "$i"; then stop "the branch ${BRANCHES[i]} is at ${REMOTE_SHA[i]:0:7} on GitHub and at ${COMMITS[i]:0:7} in $REPO_DIR: push or update it first"
  else stop "the branch ${BRANCHES[i]} is at ${REMOTE_SHA[i]:0:7} on GitHub, expected ${COMMITS[i]:0:7}"; fi
  case "${PR_STATE[i]}" in
    open) report_pr "$i" ;;
    "") miss "open $i" "pull request with base $([ "$i" -eq 0 ] && echo "$MAIN" || echo "${BRANCHES[i - 1]}")" ;;
    *) stop "pull request ${PR_NUM[i]} (${PR_URL[i]}) is closed and not merged" ;;
  esac
}

report_all() { local i; TODO=(); STOPS=0; for i in "${!COMMITS[@]}"; do report_part "$i"; done; }

load_all() { resolve_last && check_cuts && load_remote; }

cmd_check() {
  load_all || return "$EXIT_STOP"
  report_all
  [ "$STOPS" -eq 0 ] || { error "check: $STOPS thing(s) are not as expected; nothing was changed"; return "$EXIT_STOP"; }
  [ "${#TODO[@]}" -eq 0 ] || { warn "check: ${#TODO[@]} missing"; return "$EXIT_FAIL"; }
  log "check: all $N parts are in place"
}

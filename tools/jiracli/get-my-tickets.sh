#!/usr/bin/env bash
# Lists the current user's Jira tickets from a project's board, backlog or both.
set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
TOKEN_FILE="$SCRIPT_DIR/token"
source "$SCRIPT_DIR/jiracli.conf"

PROJECT=$DEFAULT_PROJECT
VIEW=""
SUBTASKS=$DEFAULT_SUBTASKS
LIMIT=$DEFAULT_LIMIT
STATUS="" EPIC="" TEXT="" PLAIN=no INTERACTIVE=no

die() { echo "Error: $*" >&2; exit 1; }

usage() {
  cat <<USAGE
Usage: $(basename "$0") [PROJECT] [BOARD|BACKLOG|ALL] [SUBTASKS|NOSUBTASKS] [options]

Lists your tickets, each with its subtasks indented below it.
The words can be in any order, in capitals or not.

  PROJECT     One of: ${!PROJECTS[*]} (default: $DEFAULT_PROJECT)
  BOARD       Tickets on the board
  BACKLOG     Tickets in the backlog
  ALL         The whole project, epics included
              (default view: $DEFAULT_VIEW; ALL when -e, -t or -s is given)
  SUBTASKS    Print subtasks; NOSUBTASKS leaves them out (default: $DEFAULT_SUBTASKS)

  -e EPIC     Only tickets under this epic or parent (e.g., HUB-105)
  -t TEXT     Only tickets containing this text (e.g., SBOM)
  -s STATUS   Only tickets with this status (e.g., 'In Progress')
  -l LIMIT    Most tickets to print, subtasks not counted (default: $DEFAULT_LIMIT)
  -p          Plain: columns separated by tabs, no title line
  -i          Open the tickets in the Jira CLI's interactive list (no indentation)
  -h, --help  This text

Closed tickets are left out unless -e, -t or -s is given.
Projects and defaults are set in $SCRIPT_DIR/jiracli.conf
USAGE
}

take_word() {
  local word=${1^^}
  case $word in
    BOARD|BACKLOG|ALL) VIEW=$word ;;
    SUBTASKS) SUBTASKS=yes ;;
    NOSUBTASKS) SUBTASKS=no ;;
    *) [[ -n "${PROJECTS[$word]:-}" ]] || die "unknown word '$1' (projects: ${!PROJECTS[*]}; see --help)"
       PROJECT=$word ;;
  esac
}

while (($#)); do
  [[ $1 == --help ]] && { usage; exit 0; }
  OPTIND=1
  while getopts "e:t:s:l:pih" opt; do
    case $opt in
      e) EPIC=$OPTARG ;;
      t) TEXT=$OPTARG ;;
      s) STATUS=$OPTARG ;;
      l) LIMIT=$OPTARG ;;
      p) PLAIN=yes ;;
      i) INTERACTIVE=yes ;;
      h) usage; exit 0 ;;
      *) exit 1 ;;
    esac
  done
  shift $((OPTIND - 1))
  if (($#)) && [[ $1 != -* ]]; then take_word "$1"; shift; fi
done

if [[ -z $VIEW ]]; then
  VIEW=$DEFAULT_VIEW
  [[ -n $EPIC$TEXT$STATUS ]] && VIEW=ALL
fi
[[ $LIMIT =~ ^[1-9][0-9]*$ ]] || die "-l needs a number above 0, got '$LIMIT'"
[[ -n "${PROJECTS[$PROJECT]:-}" ]] || die "project '$PROJECT' is not in jiracli.conf"
[[ -f $TOKEN_FILE ]] || die "Token file not found at $TOKEN_FILE"
[[ -f $JIRA_CLI_CONFIG ]] || die "Jira CLI settings not found at $JIRA_CLI_CONFIG (run: jira init)"
read -r PROJECT_KEY BOARD_ID <<<"${PROJECTS[$PROJECT]}"
TOKEN=$(tr -d '[:space:]' <"$TOKEN_FILE")
LOGIN=$(sed -n 's/^login: *//p' "$JIRA_CLI_CONFIG")
SERVER=$(sed -n 's/^server: *//p' "$JIRA_CLI_CONFIG")

quote() { local v=${1//\\/\\\\}; printf '"%s"' "${v//\"/\\\"}"; }

OPEN_ONLY=no
JQL="project = $(quote "$PROJECT_KEY") AND assignee = currentUser()"
[[ -n $EPIC ]] && JQL+=" AND parent = $(quote "$EPIC")"
[[ -n $TEXT ]] && JQL+=" AND text ~ $(quote "$TEXT")"
if [[ -n $STATUS ]]; then
  JQL+=" AND status = $(quote "$STATUS")"
elif [[ -z $EPIC && -z $TEXT ]]; then
  OPEN_ONLY=yes
  JQL+=" AND statusCategory != Done"
fi

# ask PATH [curl data...]: the token goes to curl on stdin, never as an argument
ask() {
  local reply code path=$1
  shift
  reply=$(printf 'user = "%s:%s"\n' "$LOGIN" "$TOKEN" |
    curl -sS -K - --max-time "$HTTP_TIMEOUT" -w '\n%{http_code}' -H 'Accept: application/json' \
      -G "$SERVER/rest/$path" --data "maxResults=$PAGE_SIZE" \
      --data-urlencode "fields=summary,status,issuetype,parent,subtasks" "$@") || die "Jira did not answer"
  code=${reply##*$'\n'}
  reply=${reply%$'\n'*}
  [[ $code == 200 ]] || die "Jira answered $code: $(jq -r '.errorMessages | join(" ")' <<<"$reply" 2>/dev/null || echo "check the token")"
  printf '%s' "$reply"
}

# get_board issue|backlog: every page of the board's list
get_board() {
  local start=0 page count total pages=""
  while :; do
    page=$(ask "agile/1.0/board/$BOARD_ID/$1" --data-urlencode "jql=$JQL" --data "startAt=$start")
    pages+=$page
    count=$(jq '.issues | length' <<<"$page")
    total=$(jq '.total' <<<"$page")
    start=$((start + count))
    if ((count == 0 || start >= total)); then break; fi
  done
  jq -cs 'map(.issues) | add' <<<"$pages"
}

# get_project: every page of the project search, in the board's order
get_project() {
  local next="" page pages=""
  while :; do
    page=$(ask "api/3/search/jql" --data-urlencode "jql=$JQL ORDER BY Rank ASC" \
      ${next:+--data-urlencode "nextPageToken=$next"})
    pages+=$page
    next=$(jq -r '.nextPageToken // empty' <<<"$page")
    if [[ -z $next ]]; then break; fi
  done
  jq -cs 'map(.issues) | add' <<<"$pages"
}

case $VIEW in
  BACKLOG) ISSUES=$(get_board backlog) ;;
  ALL) ISSUES=$(get_project) ;;
  BOARD)
    ISSUES=$(get_board issue)
    BACKLOG=$(get_board backlog)
    ISSUES=$(jq -c --slurpfile backlog <(printf '%s' "$BACKLOG") \
      '($backlog[0] | map({(.key): true}) | add // {}) as $b | map(select($b[.key] | not))' <<<"$ISSUES") ;;
  *) die "DEFAULT_VIEW in jiracli.conf must be BOARD, BACKLOG or ALL" ;;
esac

if [[ $INTERACTIVE == yes ]]; then
  KEYS=$(jq -r --arg subtasks "$SUBTASKS" --argjson limit "$LIMIT" \
    'map(select($subtasks == "yes" or (.fields.issuetype.subtask | not)) | .key)[:$limit] | join(",")' <<<"$ISSUES")
  [[ -n $KEYS ]] || { echo "$PROJECT $VIEW: 0 tickets"; exit 0; }
  export JIRA_API_TOKEN=$TOKEN
  exec jira issue list -p "$PROJECT_KEY" -q "key in ($KEYS)" --paginate "0:$PAGE_SIZE"
fi

jq -r -f "$SCRIPT_DIR/tickets.jq" --arg server "$SERVER" --arg subtasks "$SUBTASKS" --arg open "$OPEN_ONLY" \
  --argjson limit "$LIMIT" --arg plain "$PLAIN" --arg title "$PROJECT $VIEW" <<<"$ISSUES"

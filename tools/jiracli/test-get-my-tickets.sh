#!/usr/bin/env bash
# Tests get-my-tickets.sh with a fake Jira; needs no network and no token.
set -euo pipefail
case "${1:-}" in
  -h|--help) echo "Usage: $(basename "$0")   Tests get-my-tickets.sh with a fake Jira."; exit 0 ;;
esac

HERE=$(dirname "$(readlink -f "$0")")
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/home/.config/.jira"
cp "$HERE"/{get-my-tickets.sh,jiracli.conf,tickets.jq} "$WORK/"
sed -i 's/^PAGE_SIZE=.*/PAGE_SIZE=2/' "$WORK/jiracli.conf"
echo fake-token >"$WORK/token"
printf 'login: me@example.com\nserver: https://jira.example\n' >"$WORK/home/.config/.jira/.config.yml"

# On the board: T-1 (subtasks T-2 open, T-3 closed), T-4. Backlog: T-2, T-5 and T-7 (parent T-6 is not listed)
jq -n '
  def st($n; $c): {name: $n, statusCategory: {key: $c}};
  def i($k; $s; $sub; $p; $subs): {key: $k, fields: {summary: "Title \($k)", status: $s, issuetype: {subtask: $sub}, parent: $p, subtasks: $subs}};
  def ref($k; $s): {key: $k, fields: {summary: "Title \($k)", status: $s}};
  st("To Do"; "new") as $todo | st("cancel"; "done") as $closed
  | [i("T-1"; $todo; false; null; [ref("T-2"; $todo), ref("T-3"; $closed)]),
     i("T-2"; $todo; true; ref("T-1"; $todo); []), i("T-4"; $todo; false; null; []),
     i("T-5"; $todo; false; null; []), i("T-7"; $todo; true; ref("T-6"; $closed); [])]' >"$WORK/issues.json"

cat >"$WORK/bin/curl" <<'FAKE'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "$@" >>"$WORK/args"
start=0 filter=.
for a in "$@"; do
  case $a in
    */backlog) filter='map(select(.key | IN("T-2", "T-5", "T-7")))' ;;
    startAt=*) start=${a#*=} ;;
    nextPageToken=*) start=${a#*=} ;;
  esac
done
if [[ -n ${FAKE_CODE:-} ]]; then printf '{"errorMessages":["fake refusal"]}\n%s' "$FAKE_CODE"; exit 0; fi
jq -c --argjson s "$start" "$filter"' | {total: length, issues: .[$s:$s + 2]}
  + (if length > $s + 2 then {nextPageToken: "\($s + 2)"} else {} end)' "$WORK/issues.json"
printf '\n200'
FAKE
printf '#!/usr/bin/env bash\necho "jira $*"\n' >"$WORK/bin/jira"
chmod +x "$WORK/bin/"*

PASS=0 FAIL=0
run() { : >"$WORK/args"; OUT=$(WORK="$WORK" HOME="$WORK/home" PATH="$WORK/bin:$PATH" "$WORK/get-my-tickets.sh" "$@" 2>&1) && CODE=0 || CODE=$?; }
check() { if [[ $2 == "$3" ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %q\n  got:      %q\n' "$1" "$3" "$2"; fi; }
keys() { cut -f1,2 <<<"$OUT" | sed -E 's/^(\t?T-[0-9]+).*/\1/' | tr '\n' ' '; }
sent() { if grep -qF -- "$1" "$WORK/args"; then echo yes; else echo no; fi; }

run -p;                    check "default is the board with subtasks" "$(keys)" $'T-1 \tT-2 T-4 '
check "closed tickets are left out" "$(sent 'statusCategory != Done')" yes
check "HUB board is asked" "$(sent '/board/661/issue')" yes
check "the token is not an argument" "$(sent fake-token)" no
run -p NOSUBTASKS;         check "board without subtasks" "$(keys)" 'T-1 T-4 '
run -p backlog;            check "backlog shows the parents of its subtasks" "$(keys)" $'T-1 \tT-2 T-5 T-6 \tT-7 '
run -p BACKLOG nosubtasks; check "backlog without subtasks" "$(keys)" 'T-5 '
run -p ALL;                check "all, over several pages" "$(keys)" $'T-1 \tT-2 T-4 T-5 T-6 \tT-7 '
run -p -t x;               check "a filter shows closed subtasks and searches everything" "$(keys)" $'T-1 \tT-2 \tT-3 T-4 T-5 T-6 \tT-7 '
check "a filter uses the project search" "$(sent 'search/jql')" yes
run BOARD -s 'In "X"';     check "BOARD is kept with a filter" "$(sent '/board/661/issue')" yes
check "quotes in a filter are escaped" "$(sent 'status = "In \"X\""')" yes
run -l 1 SWR ALL -p;       check "limit counts tickets, not subtasks" "$(keys)" $'T-1 \tT-2 '
check "SWR uses the key SW" "$(sent 'project = "SW"')" yes
run -l 1 ALL;              check "title says when tickets are cut" "${OUT%%$'\n'*}" 'HUB ALL: 1 of 4 tickets (-l prints more)'
run -i;                    check "interactive list gets the same tickets" "$OUT" 'jira issue list -p HUB -q key in (T-1,T-4) --paginate 0:2'
run NOPE;                  check "unknown word stops" "$CODE" 1
run -l x;                  check "bad limit stops" "$CODE" 1
run --help;                check "help" "$CODE" 0
FAKE_CODE=400 run;         check "a refusal is printed once, without a list" "$CODE $OUT" '1 Error: Jira answered 400: fake refusal'
FAKE_CODE=400 run ALL;     check "a refusal of ALL is printed once" "$CODE $OUT" '1 Error: Jira answered 400: fake refusal'

echo "$PASS passed, $FAIL failed"
((FAIL == 0))

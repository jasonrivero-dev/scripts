#!/usr/bin/env bash
# Tests stacked-prs.sh with a local bare repository and stand-ins for gh and git push. Never contacts GitHub.
set -uo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
[ "${1:-}" != -h ] && [ "${1:-}" != --help ] || { echo "Usage: $(basename "$0")   runs every test; exit 1 when one fails"; exit 0; }
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; sed 's/^/     /' "$TMP/out"; fi; }
T="$(mktemp -d)"; export TMP="$T"
trap 'rm -rf "${T:?}"' EXIT
export REAL_GIT="$(type -P git)" FAKE="$T/fake" BARE="$T/remote/Acme/cat" HOME="$T/home" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
BIN="$T/bin"; TOOL="$T/repo/tools/githubcli"; W="$T/work"
mkdir -p "$BIN" "$HOME" "$T/repo/lib" "$TOOL"
cp "$HERE/../../lib/dev-log-lib" "$T/repo/lib/"; cp -r "$HERE/stacked-prs.sh" "$HERE/lib" "$TOOL/"

cat >"$BIN/git" <<'X2'
#!/bin/bash
# Real git, except push: it is logged and done by setting the ref in the bare repository; an existing ref is refused.
a=("$@"); [ "$1" != -C ] || a=("${@:3}")
if [ "${a[0]}" = push ]; then
  echo "push ${a[*]:1}" >>"$FAKE/changes"
  [ ! -e "$FAKE/push.fail" ] || exit 1
  spec="${a[*]: -1}"; exec "$REAL_GIT" -C "$BARE" update-ref "${spec#*:}" "${spec%%:*}" 0000000000000000000000000000000000000000
fi
exec "$REAL_GIT" "$@"
X2
cat >"$BIN/gh" <<'X2'
#!/usr/bin/env python3
import json, os, subprocess, sys
fake, a = os.environ["FAKE"], sys.argv[1:]
if a[:2] == ["auth", "login"]: open(f"{fake}/login", "w").close(); sys.exit(0)
assert a[0] == "api", a
db = f"{fake}/prs.json"; prs = json.load(open(db))
method, fields, path, i = "GET", {}, None, 1
while i < len(a):
    if a[i] == "--method": method = a[i + 1]; i += 2
    elif a[i] in ("-f", "-F"):
        k, v = a[i + 1].split("=", 1)
        if a[i] == "-F": v = open(v[1:]).read() if v[0] == "@" else json.loads(v)
        fields[k] = v; i += 2
    elif a[i] == "--jq": i += 2
    elif a[i] in ("--paginate", "--silent"): i += 1
    else: path = a[i]; i += 1
if path == "user": print(open(f"{fake}/user").read().strip()) if os.path.exists(f"{fake}/user") else sys.exit(1); sys.exit(0)
if "/compare/" in path:
    old, new = path.split("/compare/")[1].split("...")
    print("ahead" if subprocess.run([os.environ["REAL_GIT"], "-C", os.environ["BARE"], "merge-base", "--is-ancestor", old, new]).returncode == 0 else "diverged"); sys.exit(0)
if method == "GET": print(json.dumps(prs)); sys.exit(0)
open(f"{fake}/changes", "a").write(f"{method} {path} {' '.join(sorted(fields))}\n")
left = f"{fake}/gh.left"
if os.path.exists(left):
    n = int(open(left).read())
    if n == 0: sys.exit(1)
    open(left, "w").write(str(n - 1))
if method == "POST":
    assert fields["draft"] is True
    n = max([p["number"] for p in prs] + [0]) + 1
    p = dict(number=n, title=fields["title"], body=fields["body"].rstrip("\n").replace("\n", "\r\n"), state="open", draft=True, merged_at=None, base={"ref": fields["base"]},
             head={"ref": fields["head"], "repo": {"full_name": "Acme/cat"}}, user={"login": "me"}, html_url=f"https://github.test/pull/{n}")
    prs.append(p); print(f"{n}|{p['html_url']}")
else:
    p = next(p for p in prs if p["number"] == int(path.rsplit("/", 1)[1]))
    for k, v in fields.items(): p[k] = {"ref": v} if k == "base" else v
    if "base" in fields: print(fields["base"])
json.dump(prs, open(db, "w"))
X2
chmod +x "$BIN"/*
export PATH="$BIN:$PATH"

commit() { echo "$2" >"$W/$1"; "$REAL_GIT" -C "$W" add -A; "$REAL_GIT" -C "$W" commit -q -m "$1"; "$REAL_GIT" -C "$W" rev-parse HEAD; }
bare() { "$REAL_GIT" -C "$BARE" "$@"; }
world() { # main, then parts of 1 file each; the last part is an open pull request to main
  rm -rf "$W" "$BARE" "$FAKE" "$HOME/.cache"; mkdir -p "$FAKE" "$BARE"
  "$REAL_GIT" init -q -b main "$W"; START="$(commit base 0)"
  "$REAL_GIT" -C "$W" switch -q -c long
  C1="$(commit a 1)"; C2="$(commit b 1)"; C3="$(commit c 1)"
  bare init -q --bare -b main; "$REAL_GIT" -C "$W" remote add origin "$BARE"
  "$REAL_GIT" -C "$W" push -q origin main long
  echo me >"$FAKE/user"
  echo '[{"number":1,"title":"old","body":"old text","state":"open","draft":true,"merged_at":null,"base":{"ref":"main"},"head":{"ref":"long","repo":{"full_name":"Acme/cat"}},"user":{"login":"me"},"html_url":"https://github.test/pull/1"}]' >"$FAKE/prs.json"
  cat >"$TOOL/stacked-prs.conf" <<C
REPO=Acme/cat
REPO_DIR=$W
REMOTE=origin
MAIN=main
START=$START
PART=$C1|1|part-1|One (1/3)|
PART=$C2|1|part-2|Two (2/3)|docs/PRD.md,docs/TRD.md
PART=-|-|long|Three (3/3)|
C
  mkdir -p "$TOOL/stacked-prs"; for n in 1 2 3; do echo "Text $n." >"$TOOL/stacked-prs/part-0$n.md"; done
}
run() { "$TOOL/stacked-prs.sh" "$@" >"$T/out" 2>&1 <<<"${ANSWER-yes}"; RC=$?; }
rc() { [ "$RC" -eq "$1" ]; }
has() { grep -qF -- "$1" "$T/out"; }
hasnt() { ! has "$1"; }
unchanged() { [ ! -e "$FAKE/changes" ]; }
changes() { [ "$(wc -l <"$FAKE/changes" 2>/dev/null || echo 0)" -eq "$1" ]; }
all() { local c; for c; do eval "$c" || return 1; done; }
pr() { jq -r ".[] | select(.number == $1) | $2" "$FAKE/prs.json"; }
edit() { jq "map(if .number == $1 then $2 else . end)" "$FAKE/prs.json" >"$FAKE/n" && mv "$FAKE/n" "$FAKE/prs.json"; }
ref() { bare rev-parse -q --verify "refs/heads/$1"; }
merge_pr() { # $1 = number, $2 = commit, $3 = merge | squash
  local p=(-p main); [ "$3" = squash ] || p+=(-p "$2")
  bare update-ref refs/heads/main "$(bare commit-tree "$2^{tree}" "${p[@]}" -m "$3")"
  edit "$1" '.state = "closed" | .merged_at = "2026-12-30"'
}

# usage
world; run --help; check "help: exit 0 and every command" all "rc 0" "has create" "has next" "has login"
run; check "no command: exit 2" rc 2
run nope; check "unknown command: exit 2" rc 2
run create --part 1; check "--part belongs to text" rc 2
run text --part 4; check "a part that does not exist: exit 2" rc 2
check "no text of the script names a bare git or gh command to type" bash -c "! grep -nE '(error|warn|log|echo) .*(run|type) (git|gh) ' '$HERE/stacked-prs.sh' '$HERE'/lib/*.sh"
check "nothing in the script merges, forces, resets or commits" bash -c "! grep -nE 'git_repo (commit|reset|rebase|cherry-pick|merge |branch|worktree|checkout|switch|fetch|pull)|--force|push .*(-f |-d |\+)|DELETE|/merge\"|ready_for_review' '$HERE/stacked-prs.sh' '$HERE'/lib/*.sh"

# check
world; run check
check "check before create: exit 1, names what is missing, changes nothing" all "rc 1" "has 'missing: branch part-1'" "has 'missing: pull request with base part-1'" "has 'missing: base part-2 (now main)'" "has 'check: 6 missing'" unchanged
rm "$FAKE/user"; run check; check "no login: exit 3 and the command of the script" all "rc 3" "has 'stacked-prs.sh login'" unchanged
run login; check "login goes to gh" test -e "$FAKE/login"
world; sed -i 's/|1|part-2/|5|part-2/' "$TOOL/stacked-prs.conf"; run create; check "a wrong file count stops" all "rc 3" "has '1 changed files, expected 5'" unchanged
world; "$REAL_GIT" -C "$W" mv a moved; M="$(commit d 1)"; commit e 1 >/dev/null; "$REAL_GIT" -C "$W" push -q origin long; sed -i "s/^PART=$C2|1/PART=$M|4/" "$TOOL/stacked-prs.conf"; run check; check "a renamed file counts as one, as on GitHub" all "rc 1" "has '(commit ${M:0:7}, 4 files)'" "hasnt 'expected 5'" unchanged
world; sed -i "s/^PART=$C1|1/PART=$C2|2/; s/^PART=$C2|1/PART=$C1|1/" "$TOOL/stacked-prs.conf"; run create; check "parts out of order stop" all "rc 3" "has 'does not come after'" unchanged
world; "$REAL_GIT" -C "$W" remote set-url origin git@github.com:Other/cat.git; run create; check "a checkout of another repository stops" all "rc 3" "has 'expected Acme/cat'" unchanged

# create: first run, second run, refusal
world; ANSWER=no run create; check "create without yes: plan shown, nothing changed" all "rc 1" "has 'part 1/3: push the new branch part-1'" "has 'change the base of pull request 1 from main to part-2'" "has 'not confirmed'" unchanged
LONG="$(ref long)"; run create
check "create: exit 0 and everything in place" all "rc 0" "has 'check: all 3 parts are in place'"
check "create: branches at their commits, the long branch and main untouched" all '[ "$(ref part-1)" = "$C1" ]' '[ "$(ref part-2)" = "$C2" ]' '[ "$(ref long)" = "$LONG" ]' '[ "$(ref main)" = "$START" ]'
check "create: drafts with the right bases" all '[ "$(pr 2 .base.ref)" = main ]' '[ "$(pr 3 .base.ref)" = part-1 ]' '[ "$(pr 1 .base.ref)" = part-2 ]' '[ "$(pr 2 .draft)$(pr 3 .draft)$(pr 1 .draft)" = truetruetrue ]'
check "create: title, documents, links and merge note" all '[ "$(pr 1 .title)" = "Three (3/3)" ]' 'pr 3 .body | grep -qF "docs/PRD.md"' 'pr 3 .body | grep -qF "Previous: [part 1](https://github.test/pull/2)"' 'pr 3 .body | grep -qF "Next: [part 3](https://github.test/pull/1)"' 'pr 1 .body | grep -qF "Create a merge commit"' '! pr 1 .body | grep -qi "next:"'
rm "$FAKE/changes"; run create; check "create again: already done, no question, nothing changed" all "rc 0" "has 'create: already done'" "hasnt 'Type yes'" unchanged
run check; check "check after create: exit 0" all "rc 0" "hasnt 'missing:'" unchanged
echo "New text." >"$TOOL/stacked-prs/part-01.md"; run create; check "a changed text in the settings: only that pull request is changed" all "rc 0" "changes 1" 'pr 2 .body | grep -q "New text"'

# interrupted runs
for left in 0 1 2 3 4; do
  world; echo "$left" >"$FAKE/gh.left"; run create; first=$RC; rm -f "$FAKE/gh.left"; run create
  check "stopped after $left change(s) on GitHub: the next run completes, no double pull request" all "[ $first -eq 1 ]" "rc 0" '[ "$(jq length "$FAKE/prs.json")" -eq 3 ]' "has 'all 3 parts are in place'"
done
world; touch "$FAKE/push.fail"; run create; check "a failed push: exit 1, no pull request opened" all "rc 1" "has 'could not be pushed'" "changes 1"

# not as expected
world; bare update-ref refs/heads/part-1 "$START"; run create; check "a branch at another commit stops, not overwritten" all "rc 3" "has 'expected ${C1:0:7}'" unchanged '[ "$(ref part-1)" = "$START" ]'
world; edit 1 '.user.login = "other"'; run create; check "a pull request of someone else stops" all "rc 3" "has 'belongs to other'" unchanged
world; edit 1 '.base.ref = "release"'; run create; check "pull request 1 with an unknown base stops" all "rc 3" "has 'has the base release'" unchanged
world; edit 1 '.base.ref = "part-2" | .title = "Three (3/3)"'; run create; check "pull request 1 already on part 2: base kept, the rest is made" all "rc 0" "hasnt 'change the base'"
world; edit 1 '.state = "closed"'; run create; check "a closed pull request stops" all "rc 3" "has 'closed and not merged'" unchanged
world; commit d 1 >/dev/null; run create; check "unpushed commits on the last part stop" all "rc 3" "has 'push or update it first'" unchanged
world; run create; D="$(commit d 1)"; bare fetch -q "$W" "+long:long"; rm "$FAKE/changes"; run check; check "a correction pushed to the last part is fine" all "rc 0" "has '${D:0:7}, 2 files'" unchanged
run create; edit 2 '.draft = false'; run check; check "a pull request marked as ready is fine" all "rc 0" "has 'pull/2), open'"

# next
world; run next; check "next before create: exit 1, names create" all "rc 1" "has 'does not exist yet'" unchanged
run create; rm "$FAKE/changes"; run next; check "next with nothing merged: exit 1, nothing changed" all "rc 1" "has 'part 1/3 is not merged yet'" unchanged
merge_pr 2 "$C1" merge; run check; check "check after a merge names next" all "rc 1" "has 'part 1 is merged: run'" unchanged
run create; check "create leaves the step of next alone" all "rc 0" "has 'already done'" unchanged
run next; check "next after a merge: part 2 points at main" all "rc 0" '[ "$(pr 3 .base.ref)" = main ]' "changes 1"
run check; check "check after next: exit 0" rc 0
rm "$FAKE/changes"; run next; check "next again: nothing changed" all "rc 1" "has 'part 2/3 is not merged yet'" unchanged
bare update-ref -d refs/heads/part-1; run create; check "a deleted branch of a merged part is not made again" all "rc 0" unchanged
bare update-ref refs/heads/main "$(bare commit-tree 'main^{tree}' -p main -m other)"; run check; check "main moved by another change: still fine" rc 0
merge_pr 3 "$C2" merge; run next; check "next after part 2: the last part points at main" all "rc 0" '[ "$(pr 1 .base.ref)" = main ]'
merge_pr 1 "$(ref long)" merge; run next; check "all merged: already done" all "rc 0" "has 'all 3 parts are merged'"
run check; check "all merged: check is green" rc 0
world; run create; rm "$FAKE/changes"; merge_pr 2 "$C1" squash; run next; check "a squash merge stops with the reason" all "rc 3" "has 'squash or rebase merge'" unchanged '[ "$(pr 3 .base.ref)" = part-1 ]'
world; run create; rm "$FAKE/changes"; edit 3 '.state = "closed" | .merged_at = "x"'; run check; check "a part merged into another part stops" all "rc 3" "has 'was merged into part-1, not into main'" unchanged

# the real settings
check "the real settings: ten parts, one text each" bash -c "[ \$(grep -c '^PART=' '$HERE/stacked-prs.conf') -eq 10 ] && [ \$(ls '$HERE/stacked-prs' | wc -l) -eq 10 ]"
echo; echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

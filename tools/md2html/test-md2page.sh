#!/usr/bin/env bash
# Tests md2page.py in throwaway repositories. Opens nothing.
set -uo pipefail
case "${1:-}" in -h|--help) echo "Usage: $(basename "$0")   Tests md2page.py in throwaway repositories."; exit 0 ;; esac

HERE="$(cd "$(dirname "$0")" && pwd)"
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
A="$TMP/a"; B="$TMP/b"; P="$A/local/html"; OUT="$TMP/out"
mkdir -p "$A/docs/sub" "$B" "$TMP/plain" "$TMP/bin"; git init -q "$A"; git init -q "$B"; printf 'x' >"$A/.gitignore"
run() { "$HERE/md2page.py" "$@" >"$OUT" 2>&1; RC=$?; }

cat >"$A/docs/ONE.md" <<'MD'
# First document
See [two](sub/TWO.md#part-b), [other repo](../../b/B.md), [script](../run.sh), [web](https://example.com/x.md), [gone](GONE.md), [here](#steps).
<script>alert(1)</script>

## Steps
| Step | Where | Status | Command | Note | Expected | If it differs |
|---|---|---|---|---|---|---|
| 1 | terminal 1 | [ ] | `echo a \| cat` | a note | `a` | stop |
| 2 | browser | [x] | open **the page**<br>name: `a`<br>`b` | | it opens | |

| Name | Value |
|---|---|
| plain | table |

```bash
echo block
```
MD
printf '# Two\n\n## Part B\nBack to [one](../ONE.md).\n' >"$A/docs/sub/TWO.md"
printf '# B\n' >"$B/B.md"; touch "$A/run.sh"
printf '# Loose\n' >"$TMP/plain/L.md"

run --help; check "--help exits 0" test "$RC" -eq 0
run "$A/docs/ONE.md"; O="$P/docs/ONE.html"
check "page in local/html with the same folders, exit 0" bash -c "[ $RC -eq 0 ] && [ -s '$O' ]"
check "linked documents get their pages, in the other repository too" test -s "$P/docs/sub/TWO.html" -a -s "$B/local/html/B.html"
check "a .md link opens the page, with its anchor" has 'href="sub/TWO.html#part-b"' "$O"
check "a link to another repository opens its page" has 'href="../../../../b/local/html/B.html"' "$O"
check "a link to another kind of file opens the original" has 'href="../../../run.sh"' "$O"
check "a missing file is no link and is reported" bash -c "grep -q 'does not exist: GONE.md' '$OUT' && ! grep -q 'href=\"[^\"]*GONE' '$O'"
check "a web link stays" has 'href="https://example.com/x.md"' "$O"
check "a script in a document cannot run: only the page's own is allowed" bash -c "grep -q \"script-src 'sha256-\" '$O' && ! grep -q \"script-src[^;]*unsafe\" '$O'"
check "a table of steps becomes cards, ticks kept" bash -c "[ \$(grep -o '<article class=\"card\">' '$O' | wc -l) -eq 2 ] && [ \$(grep -o 'class=\"tick\"[^>]*checked' '$O' | wc -l) -eq 1 ]"
check "a page with ticks has one clear button, a page without has none" bash -c "[ \$(grep -o 'id=\"reset\"' '$O' | wc -l) -eq 1 ] && ! grep -q 'id=\"reset\"' '$P/docs/sub/TWO.html'"
check "where comes first, the tick stands before the expected result" bash -c "grep -q '<b class=\"number\">1</b><div><p class=\"where\">Where: terminal 1</p><div class=\"command\">' '$O' && grep -q 'done\"></div><div class=\"results\">' '$O'"
check "values after a label share one copy box" bash -c "tr '\\n' '~' <'$O' | grep -q '<span class=\"label\">name</span><pre>a~b</pre><button'"
check "a pipe in a command is kept" has '<pre>echo a | cat</pre>' "$O"
check "another table stays a table" has '<table>' "$O"
check "one ignore line per repository" bash -c "[ \$(grep -cx '/local/html/' '$A/.gitignore') -eq 1 ] && [ \$(grep -cx '/local/html/' '$B/.gitignore') -eq 1 ] && git -C '$A' check-ignore -q local/html/docs/ONE.html"
run "$A/docs/ONE.md"
check "second run: already up to date, no second ignore line" bash -c "grep -q '^already up to date: ' '$OUT' && grep -q 'linked pages: 2 already up to date' '$OUT' && [ \$(grep -cx '/local/html/' '$A/.gitignore') -eq 1 ]"
echo 'New text.' >>"$A/docs/sub/TWO.md"; run "$A/docs/ONE.md"
check "a changed linked document is rebuilt" bash -c "grep -q '1 updated' '$OUT' && grep -q 'New text' '$P/docs/sub/TWO.html'"
run "$TMP/plain/L.md"; check "a file outside a repository" test -s "$TMP/plain/local/html/L.html"
run "$A/run.sh"; check "another kind of file is refused" test "$RC" -eq 1

printf '#!/bin/sh\necho "$1" >"%s/opened"\necho noise\nsleep 5\n' "$TMP" >"$TMP/bin/google-chrome"; chmod +x "$TMP/bin/google-chrome"
START=$SECONDS; PATH="$TMP/bin:$PATH" run "$A/docs/ONE.md" --open; TOOK=$((SECONDS - START)); sleep 0.5
check "--open: Chrome gets the page, the terminal stays free and quiet" bash -c "[ $TOOK -lt 4 ] && [ \"\$(cat '$TMP/opened')\" = 'file://$O' ] && ! grep -q noise '$OUT'"

cat >"$A/GUIDE.md" <<'MD'
# Guide
Only for readers of the Markdown.

### Notes
- Keep going, see row 2.

### Part
| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **1**<br>Owner &middot; [ ] | `one; two`<br>Acts on: Laptop | it runs | `a; b`; exit `0` | `bad: x`: row 2. Other: send it |
| **2**<br>Owner &middot; [ ] | open it<br>Acts on: Host, from the laptop | only if you like | fine | send it |
| **3**<br>Owner &middot; [ ] | `three`<br>Acts on: Laptop | end | ok | send it |
MD
run "$A/GUIDE.md"; G="$P/GUIDE.html"
check "a step guide gets one panel per step" bash -c "[ $RC -eq 0 ] && [ \$(grep -o 'class=\"panel\" id=\"step-' '$G' | wc -l) -eq 3 ]"
check "expected results are a list, code is never split" has '<li><code>a; b</code></li><li>Exit <code>0</code></li>' "$G"
check "a problem and its answer are a pair, row 2 is a link" has '<dt><code>bad: x</code></dt><dd><a href="#step-2">Step 2</a></dd>' "$G"
check "the server mark and the skip button" bash -c "[ \$(grep -o 'Acts on the server' '$G' | wc -l) -eq 1 ] && [ \$(grep -o 'class=\"skip\"' '$G' | wc -l) -eq 1 ]"
sed -i 's/^| \*\*2\*\*/| **7**/' "$A/GUIDE.md"; run "$A/GUIDE.md"
check "a wrong step number stops with a message, the old page stays" bash -c "[ $RC -eq 1 ] && grep -q 'step 7 comes after step 1' '$OUT' && [ -s '$G' ]"

if command -v node >/dev/null; then
  node "$HERE/test-step-guide.js" "$G" >"$OUT"; cat "$OUT"
  check "ticking, skipping, returning and clearing work" hasnt FAIL "$OUT"
  node "$HERE/test-document.js" >"$OUT"; cat "$OUT"
  check "a document keeps its ticks and marks all steps up to one" hasnt FAIL "$OUT"
fi
echo "passed $PASSES, failed $FAILS"
[ "$FAILS" -eq 0 ]

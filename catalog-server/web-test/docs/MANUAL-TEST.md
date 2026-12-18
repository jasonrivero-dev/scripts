# Manual test: web test server (HUB-130)

Layer 3 and layer 5 of `/validate`. Procedure details: `catalog-server/web-test/docs/WEB-TEST.md`, sections 2, 3 and 5. Every row is run in order. Fill the Result column with `pass`, or `fail` and what you saw.

## What the prototype is and what "confirmed" means

**What it is:** a browser page, served by a small local server, that shows real answers of the catalog read API on screen: the bundle versions, exact bundle and version lookups, and robots with their installed bundles, components and other packages. It is read-only, adds mock SBOM and release-note content marked MOCK, has a Diagnostics panel with timing and statistics, and saves your notes to `projects/web-test-server/API-GAPS.md`. It is a test tool, not a product.

**Where it runs:** on this machine, in three terminals and one browser. The page is `http://127.0.0.1:8490/`; it talks to the read API at `http://127.0.0.1:8480`, which reads the database `catalog`. The database must be set up and filled ([DATABASE.md](../../docs/DATABASE.md), sections 2 and 3).

**What you look at:** the three tabs (Bundle list, Bundle batch, Robots), the green banner naming the endpoint, the MOCK panel, the Diagnostics panel, the error messages in part E, and the notes file in part F.

**What "confirmed" means:** every row of parts A to G shows `pass` in the Result column, and the list of what the API lacked (row F4) exists. Say "confirmed" to your session. It then runs `/validate` layer 4 (code review of the prototype) and records layer 5 from this table. A row that shows `fail` is sent with what you saw; nothing is confirmed until it is fixed and the row passes.

Run all commands from `~/dev/scripts/catalog-server`. Local endpoint only; the cloud endpoint does not exist yet.

Sample values: bundle pair `novarc-bundle-3rd:1.1.0` (seen on Bundle list), robot `novarc-data-us-west-2-novai-test:NovAI-1113` (the bucket is the full bucket name; the page sends it as typed, so a `[robot_data.<key>]` key such as `novai-test` is not resolved).

## The three tabs

| Tab | API route | What it does | Input |
|-----|-----------|--------------|-------|
| Bundle list | `GET /bundle-versions` | browses all bundle versions, paged | optional filters `bundle`, `released`, `stage`, `per_page` |
| Bundle batch | `POST /bundle-versions/batch` | looks up exact `bundle:version` pairs: found record or not found | one pair per line |
| Robots | `POST /robots/batch` | looks up robots: installed bundles, components, other packages | one `robot_id` or `bucket:robot_id` per line |

Part B starts with Bundle list because it shows which bundles and versions exist, and Bundle batch needs real pairs.

## A. Start

| # | Where | Action | Expected | Result |
|---|-------|--------|----------|--------|
| A1 | terminal 1 | `./api-token.sh` | `token: already valid` or `token: created` | |
| A2 | terminal 1 | `./api-run.sh` (asks for sudo, stays busy) | API listens on `127.0.0.1:8480` | |
| A3 | terminal 2 | `./web-test/web-test.sh --check` | last line `check: everything is in place` | |
| A4 | terminal 2 | `./web-test/web-test.sh run` (stays busy) | `listening on http://127.0.0.1:8490 endpoint local http://127.0.0.1:8480` | |
| A5 | browser | open `http://127.0.0.1:8490/` | green banner `Endpoint: local (http://127.0.0.1:8480)`; tabs Bundle batch, Bundle list, Robots | |
| A6 | browser | look for any control that changes the endpoint | none exists | |
| A7 | terminal 3, `~/dev/scripts/catalog-server` | `./web-test/web-test.sh build`; keep terminals 1 and 2 running, no Ctrl-C (needed after any change to the page; see WEB-TEST.md, "After a change to the page") | each part ends in `created` or `already`; `flutter build web` ends in `created` | |
| A8 | browser | reload with Ctrl+Shift+R | Bundle list shows `released` as three buttons: any, true, false | |

## B. The three lookups

| # | Where | Action | Expected | Result |
|---|-------|--------|----------|--------|
| B1 | Bundle list | leave filters empty, Search | items, `Total: N, page P` | |
| B2 | Bundle list | set per_page `5`, Search, press Next until the last page, then Previous | Next and Previous work; Next ends on the last page | |
| B3 | Bundle list | set `bundle` = `novarc-bundle-3rd`, `released` = choice `true`, `stage` = `prod` (from the row `novarc-bundle-3rd:1.1.0`, stage prod, released true), Search | only items of that bundle with stage prod and released true; `novarc-bundle-3rd:1.1.0` is among them | |
| B4 | Bundle batch | enter `novarc-bundle-3rd:1.1.0` and `novarc-bundle-3rd:9.9.9`, Look up | one found record, one in the not-found list | |
| B5 | Bundle batch | tap the found record | the full record opens | |
| B6 | Bundle batch | turn Raw JSON on and off | the raw reply shows and hides | |
| B7 | Bundle batch | open the `MOCK SBOM and release notes` panel of the found version | content shown, labeled MOCK | |
| B8 | Robots | enter `novarc-data-us-west-2-novai-test:NovAI-1113`, Look up | one found robot with bucket, id, report outcome `ok`, snapshot time, 0 bundles, 14 other packages | |
| B9 | Robots | enter `NovAI-1555` (no bucket), Look up | one found robot with 15 other packages | |
| B10 | Robots | enter `novarc-data-us-west-2-swr-test:SWR-1915`, Look up | a found robot with a malformed report outcome, no snapshot, no bundles, no packages | |
| B11 | Robots | enter `novarc-data-us-west-2-novai-test:NO-SUCH-ROBOT`, Look up | Found (0); the reference in the not-found list | |
| B12 | Robots | turn Raw JSON on and off | the raw reply shows and hides | |
| B13 | any tab | submit an empty list | `HTTP 400 <code>: <message>`; the form stays usable | |
| B14 | Bundle list | set stage to a value the API refuses, Search | `HTTP 400 <code>: <message>` | |
| B15 | Bundle batch | submit 201 pairs | `HTTP 400 <code>: <message>` | |

## C. Diagnostics

| # | Where | Action | Expected | Result |
|---|-------|--------|----------|--------|
| C1 | Diagnostics panel | read it before any checkbox is ticked | nothing detailed shown; the three checkboxes are off | |
| C2 | Diagnostics panel | tick Timing, make a lookup | `browser <ms> ms; token ..., api ..., total ... ms` | |
| C3 | Diagnostics panel | tick Request details, make a lookup | `sent: <METHOD> <path> query=<keys> body=<bytes> auth=present; reply: <status> <content type> <bytes> bytes` | |
| C4 | Diagnostics panel | tick Statistics after at least 3 lookups | one row per route with count, errors, min, avg, p95, max | |
| C5 | Diagnostics panel | compare the `browser` time of a lookup of up to 200 items | under 2000 ms | |
| C6 | Diagnostics panel | compare the Statistics count of one route with the lookups you made on it | equal | |

## D. Security

| # | Where | Action | Expected | Result |
|---|-------|--------|----------|--------|
| D1 | browser developer tools, Network tab | open a lookup request, then its Headers and Response | no `Authorization` header, no token text | |
| D2 | browser developer tools, Network tab | open `index.html` and any `.js` file | no token text | |
| D3 | terminal 3 | `grep -rlF -f ~/.config/novarc-catalog-api/test-token.jwt web-test/app/build/web` | no output (exit 1) | |
| D4 | terminal 3 | `ps -eo args \| grep -c -F -f ~/.config/novarc-catalog-api/test-token.jwt` | `0` | |
| D5 | terminal 2 | read the server log lines of all lookups so far | no token text | |
| D6 | terminal 3 | `grep -c -F -f ~/.config/novarc-catalog-api/test-token.jwt ../projects/web-test-server/API-GAPS.md` after F1 | `0` or the file is missing before F1 | |

## E. Failures

| # | Where | Action | Expected | Result |
|---|-------|--------|----------|--------|
| E1 | terminal 1 | Ctrl-C the API, then make a lookup | `Endpoint local: the API server cannot be reached; start it with api-run.sh.` | |
| E2 | terminal 1 | `./api-run.sh`, then make a lookup | the result again, no restart of the web server | |
| E3 | terminal 3 | `./api-token.sh --new --ttl 1`, wait 35 seconds, make a lookup | `Endpoint local: the token was refused; run api-token.sh.` | |
| E4 | terminal 3 | `./api-token.sh --new`, make a lookup | the result again, no restart of the web server | |
| E5 | terminal 2 | Ctrl-C the web server, then press a lookup in the open page | `The web test server cannot be reached; check that it is still running.` | |
| E6 | terminal 2 | `./web-test/web-test.sh run` | the page works again after a reload | |
| E7 | terminal 3 | `./web-test/web-test.sh run --endpoint bogus` | `unknown endpoint: bogus (choose from local,cloud)`, exit 2 | |
| E8 | terminal 3 | `./web-test/web-test.sh run --endpoint cloud` | `endpoint cloud: no address set in web-test.conf` | |

## F. Notes and gaps

| # | Where | Action | Expected | Result |
|---|-------|--------|----------|--------|
| F1 | any tab | type a note, save | `Note saved.` | |
| F2 | terminal 3 | `tail -n 3 ../projects/web-test-server/API-GAPS.md` | a last line `- <time> [<screen>] <text>`, no token, no reply body | |
| F3 | each of the other two tabs | save one note each | `Note saved.`; two more lines with the other screen names | |
| F4 | the gaps file | write, from the notes, the list of what the API lacked for the UI (PRD goal 7) | list exists | |

## G. Stop

| # | Where | Action | Expected | Result |
|---|-------|--------|----------|--------|
| G1 | terminals 2 and 1 | Ctrl-C in 2, then in 1 | both programs stop | |

## Not covered here

Covered by the automated tests (server tests against a stub API, run in layer 2): a 500 or 503 from the API (PRD acceptance criterion 5), and the endpoint address rules. The cloud endpoint is untested until the cloud API exists.

# Test on the laptop: web test app

- Tick a step when it matches. If not, send its number and what you saw.
- One tab at a time, left to right.
- All ticked: say "confirmed".

## A. Start

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | terminal 2 | press Ctrl+C if the page's server still runs | the prompt is back | [ ] |
| A2 | terminal 1 | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| A3 | terminal 1, asks for sudo | `./cat-ctl.sh start all`<br>`./cat-ctl.sh status all` | last line: `https://localhost: answers 401 without a token` | [ ] |
| A4 | terminal 1 | `./api-token.sh --new` | `token: created`<br>valid one hour; `the token was refused` later: repeat this step | [ ] |
| A5 | terminal 1 | `./robot-mock.sh generate` | `generate: 200 reports written` or `generate: already generated` | [ ] |
| A6 | terminal 1 | `./robot-mock.sh load` | `load: created 200 robot(s)` or `already loaded 200` | [ ] |
| A7 | terminal 1, takes minutes | `./web-test/web-test.sh build` | last line ends in `created` or `already` | [ ] |
| A8 | terminal 1 | `./web-test/web-test.sh --check` | `check: everything is in place` | [ ] |
| A9 | terminal 2: starts the page's server, stays busy | `cd ~/dev/scripts/catalog-server && ./web-test/web-test.sh run` | `listening on http://127.0.0.1:8490 endpoint local https://localhost` | [ ] |
| A10 | browser | `http://127.0.0.1:8490/`<br>reload: Ctrl+Shift+R | green banner `Endpoint: local (https://localhost)`<br>four tabs: Bundle batch, Bundle list, Robots, Robot search<br>no control to change the endpoint | [ ] |
| A11 | browser, Diagnostics at the bottom | look at Timing, Request details, Statistics | all three off | [ ] |
| A12 | browser, Diagnostics at the bottom | tick all three; leave them on | all three on | [ ] |
| A13 | browser, tabs | rest the mouse on each of the four tabs, left to right | a help bubble per tab, first lines:<br>`Check bundle versions you already know.`<br>`Browse the bundle versions of the catalog.`<br>`See what is installed on robots you already know.`<br>`Find the robots that have a bundle.`<br>it goes away when the mouse leaves | [ ] |
| A14 | browser, last line of the page | look at the line under Diagnostics | `Version 1.1.0-rc2, built <date and time>`<br>the time of the last build that said `created` in A7 | [ ] |
| A15 | browser, top right | click API | a page `Catalog API: endpoints` | [ ] |
| A16 | page Catalog API | scroll down once | four cards:<br>`POST /bundle-versions/batch`<br>`GET /bundle-versions`<br>`POST /robots/batch`<br>`POST /robots/search`<br>each with Parameters and Errors | [ ] |
| A17 | page Catalog API, first card | open Example request, then Example reply | a request with `novarc-bundle-3rd`, a reply with `found` and `not_found` | [ ] |
| A18 | page Catalog API, top | press Download for Postman (OpenAPI) | the file `catalog-openapi.json` is downloaded; the page stays open | [ ] |
| A19 | page Catalog API | press the back arrow, top left | the four tabs, as you left them | [ ] |

## B. Tab Bundle batch

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | tab Bundle batch | `novarc-bundle-3rd:1.1.0`<br>`novarc-bundle-3rd:9.9.9`<br>press Look up | 1.1.0 found; 9.9.9 not found | [ ] |
| B2 | tab Bundle batch, Diagnostics | read the newest lookup | `browser ... ms; token ..., api ..., total ... ms`<br>`sent: POST /bundle-versions/batch ... auth=present; reply: 200 ...` | [ ] |
| B3 | tab Bundle batch | click the found bundle, then Close | every field of the bundle | [ ] |
| B4 | tab Bundle batch | turn Raw JSON on, then off | the raw reply shows, then hides | [ ] |
| B5 | tab Bundle batch | `novarc-bundle-infrastructure:1.6.0-rc1`<br>press Look up<br>open SBOM and release notes | `No release notes.`<br>`SBOM, 1427 parts` and a list that scrolls | [ ] |
| B6 | tab Bundle batch | `novarc-bundle-3rd:1.1.1`<br>press Look up<br>open SBOM and release notes | author, date and a text that starts with `Latest release of 3rd-party software for Novarc IPCs.`<br>`No SBOM.` | [ ] |
| B7 | tab Bundle batch | empty the box<br>press Look up | `HTTP 400 bad_request: the list must hold at least one entry` | [ ] |
| B8 | terminal 1 | `seq -f 'novarc-bundle-3rd:1.1.%g' 201 \| xclip -selection clipboard` | no output; 201 lines are copied | [ ] |
| B9 | tab Bundle batch | click in the box, Ctrl+V<br>press Look up | `HTTP 400 bad_request: the list holds too many distinct pairs` | [ ] |

## C. Tab Bundle list

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| C1 | tab Bundle list | all fields empty<br>press Search | `Total: N, page 1` and items | [ ] |
| C2 | tab Bundle list | per_page: `60`<br>press Search, Next to the last page, Previous | 3 pages or more; Next is off on the last page | [ ] |
| C3 | tab Bundle list | per_page: `200`<br>press Search<br>read `browser` in Diagnostics | under 2000 ms | [ ] |
| C4 | tab Bundle list | per_page: empty<br>bundle: `novarc-bundle-3rd`<br>stage: `prod`<br>released: click true<br>press Search | `novarc-bundle-3rd:1.1.0` in the list<br>every item: stage prod, released true | [ ] |
| C5 | tab Bundle list, Diagnostics | note the count of `GET /proxy/bundle-versions`<br>press Search again | the count is one higher<br>errors, min, avg, p95, max on the same line | [ ] |
| C6 | tab Bundle list | stage: `nope`<br>press Search | `HTTP 400 bad_request: stage must be unstable, staging or prod` | [ ] |

## D. Tab Robots

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| D1 | tab Robots | `novarc-data-us-west-2-novai-test:NovAI-1113`<br>press Look up | found; outcome `ok`; Bundles (0); Other packages (14) | [ ] |
| D2 | tab Robots | `NovAI-1555`<br>press Look up | found; Other packages (15) | [ ] |
| D3 | tab Robots | turn Raw JSON on, then off | the raw reply shows, then hides | [ ] |
| D4 | tab Robots | `novarc-data-us-west-2-swr-test:SWR-1915`<br>press Look up | found; outcome `malformed`; snapshot none; Bundles (0); Other packages (0) | [ ] |
| D5 | tab Robots | `novarc-data-us-west-2-novai-test:NO-SUCH-ROBOT`<br>press Look up | Found (0); Not found (1) | [ ] |
| D6 | tab Robots | empty the box<br>press Look up | `HTTP 400 bad_request: the list must hold at least one entry` | [ ] |

## E. Tab Robot search

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| E1 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | total 50 or more; items `synthetic-mock:SWR-...` and `synthetic-mock:NovAI-...` | [ ] |
| E2 | tab Robot search | click an item, then Close | every field of the item | [ ] |
| E3 | tab Robot search | per_page: `20`<br>press Search, Next to the last page, Previous | 3 pages or more; the same total on each | [ ] |
| E4 | tab Robot search | per_page: empty<br>version: `1.1.0`<br>stage: `prod`<br>buckets: `synthetic-mock`<br>press Search | every item: `novarc-bundle-3rd:1.1.0`, stage prod | [ ] |
| E5 | tab Robot search | version, stage, buckets: empty<br>robots: `synthetic-mock:SWR-0051`<br>press Search | `Total: 1, page 1` | [ ] |
| E6 | tab Robot search | robots: empty<br>buckets: `novarc-data-us-west-2-novai-test`<br>press Search | `Total: 0, page 1`<br>`No robot matches.`<br>no real robot reports a bundle yet | [ ] |
| E7 | tab Robot search | buckets: empty<br>version: `9.9.9`<br>press Search | `Total: 0, page 1`<br>`No robot matches.` | [ ] |
| E8 | tab Robot search | version: empty<br>bundle: `3rd`<br>press Search | `HTTP 400 bad_request: bundle must be bundle-prefixed text of limited length without control characters` | [ ] |
| E9 | tab Robot search | bundle: empty<br>press Search | `HTTP 400 bad_request: the body does not have the expected fields` | [ ] |

## F. Break and recover

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| F1 | tab Robot search, all other fields empty | bundle: `novarc-bundle-3rd`<br>press Search | robots listed; stay on this tab to the end | [ ] |
| F2 | browser, F12, Network | bundle: `novarc-bundle-3rd`<br>press Search<br>open the new request: Headers, Response | no `Authorization`, no token | [ ] |
| F3 | browser, F12, Network | reload: Ctrl+Shift+R<br>open main.dart.js: Response | no token | [ ] |
| F4 | tab Robot search, all other fields empty | bundle: `novarc-bundle-3rd`<br>press Search | robots listed | [ ] |
| F5 | terminal 1 | `./cat-ctl.sh stop server` | `stopped: novarc-catalog-server.service` | [ ] |
| F6 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | `Endpoint local: the API server cannot be reached; check it with cat-ctl.sh status all.` | [ ] |
| F7 | terminal 1 | `./cat-ctl.sh start server` | `started: novarc-catalog-server.service` | [ ] |
| F8 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | robots listed | [ ] |
| F9 | terminal 1 | `./cat-ctl.sh stop https` | `stopped: novarc-catalog-https.service` | [ ] |
| F10 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | `Endpoint local: the API server cannot be reached; check it with cat-ctl.sh status all.` | [ ] |
| F11 | terminal 1 | `./cat-ctl.sh start https` | `started: novarc-catalog-https.service` | [ ] |
| F12 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | robots listed | [ ] |
| F13 | terminal 1 | `./api-token.sh --new --ttl 1`<br>wait 35 seconds | `token: created` | [ ] |
| F14 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | `Endpoint local: the token was refused; run api-token.sh.` | [ ] |
| F15 | terminal 1 | `./api-token.sh --new` | `token: created` | [ ] |
| F16 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | robots listed | [ ] |
| F17 | terminal 2, where A9 runs | no command: look at the lines already on screen<br>press Ctrl+C: stops the page's server | lines like `2026-12-28T18:31:05Z POST /proxy/robots/search 200 4ms`<br>no token (long text starting with `eyJ`)<br>the prompt is back | [ ] |
| F18 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | `The web test server cannot be reached; check that it is still running.` | [ ] |
| F19 | terminal 2: starts the page's server again, stays busy | `./web-test/web-test.sh run` | `listening on http://127.0.0.1:8490 endpoint local https://localhost`<br>`something already listens`: F17 did not stop it; press Ctrl+C where it runs, repeat F18 | [ ] |
| F20 | tab Robot search | reload: Ctrl+Shift+R<br>bundle: `novarc-bundle-3rd`<br>press Search | robots listed | [ ] |

## G. Terminal checks and stop

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| G1 | terminal 1 | `grep -rlF -f ~/.config/novarc-catalog-api/test-token.jwt web-test/app/build/web` | no output | [ ] |
| G2 | terminal 1 | `ps -eo args \| grep -c -F -f ~/.config/novarc-catalog-api/test-token.jwt` | `0` | [ ] |
| G3 | terminal 1 | `./web-test/web-test.sh run --endpoint bogus` | `unknown endpoint: bogus (choose from local,cloud)` | [ ] |
| G4 | terminal 1 | `./web-test/web-test.sh run --endpoint cloud` | `endpoint cloud: no address set in web-test.conf` | [ ] |
| G5 | terminal 2 | press Ctrl+C: stops the page's server | the prompt is back | [ ] |
| G6 | terminal 1 | `./robot-mock.sh remove` | `remove: removed 200 robot(s)` | [ ] |
| G7 | terminal 1 | `./robot-mock.sh remove` | `remove: already removed` | [ ] |
| G8 | terminal 1 | `./cat-ctl.sh status all` | `https://localhost: answers 401 without a token` | [ ] |
| G9 | the session | send what the page or the API lacked; "nothing" is an answer | the list is written | [ ] |

## Not covered here

- API errors 500 and 503: automated tests.
- The cloud endpoint: no cloud API yet.

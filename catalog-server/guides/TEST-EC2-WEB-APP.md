# Test on EC2: web test app

- Tick a step when it matches. If not, send its number and what you saw.
- One terminal, on the laptop. One tab at a time, left to right.
- All ticked: say "confirmed".

## A. Open the web port in AWS (once)

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | browser, AWS access portal | open the account `novai-dev`, then EC2<br>region, top right: Oregon | the EC2 dashboard | [ ] |
| A2 | EC2, left menu | Instances, Instances<br>row catalog-dev: click its Instance ID<br>on the page that opens: tab Security<br>under Security groups: click the link that starts with sg- | the page of that group, with a tab Inbound rules | [ ] |
| A3 | tab Inbound rules | press Edit inbound rules, then Add rule<br>Type: HTTP<br>Source: My IP | port 80, your address ending in `/32` | [ ] |
| A4 | same screen | press Save rules | the SSH 22 rule as it was, and HTTP 80 from your address | [ ] |

## B. Install

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | terminal | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| B2 | terminal | `getent hosts catalog-dev` | the public address of the host in EC2, then `catalog-dev`<br>another address: correct that line in `/etc/hosts` | [ ] |
| B3 | terminal, takes minutes | `./cat-ctl.sh deploy --env dev` | `package novarc-catalog-web-test: installed 1.1.0~rc2+... (created)`<br>last line: `web test app: already running` or `web test app: started, open http://catalog-dev/` | [ ] |
| B4 | terminal | `./catalog-host.sh install` | `web test app: already running`<br>every line of the three packages, the token and the app says `already` | [ ] |
| B5 | terminal, takes minutes: runs a sync | `./catalog-host.sh status; echo "exit $?"` | `http://catalog-dev/ opens from this laptop`<br>`https://localhost answers on the host with a trusted certificate`<br>`exit 0` | [ ] |

## C. Open the page

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| C1 | browser | `http://catalog-dev/` | orange banner `Endpoint: catalog-dev (https://localhost)`<br>four tabs: Bundle batch, Bundle list, Robots, Robot search | [ ] |
| C2 | phone, Wi-Fi off | type the address of B2 after `http://` | the page does not open | [ ] |
| C3 | browser, new tab | type the address of B2 after `http://`<br>close the tab | the same page | [ ] |
| C4 | browser, Diagnostics at the bottom | tick Timing, Request details, Statistics | all three on | [ ] |
| C5 | browser, tabs | rest the mouse on each of the four tabs, left to right | a help bubble per tab, first lines:<br>`Check bundle versions you already know.`<br>`Browse the bundle versions of the catalog.`<br>`See what is installed on robots you already know.`<br>`Find the robots that have a bundle.`<br>it goes away when the mouse leaves | [ ] |
| C6 | browser, last line of the page | look at the line under Diagnostics | `Version 1.1.0-rc2, built <date and time>, installed <date and time>`<br>both are the time of B3 | [ ] |

## D. Tab Bundle batch

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| D1 | tab Bundle batch | `novarc-bundle-3rd:1.1.0`<br>`novarc-bundle-3rd:9.9.9`<br>press Look up | 1.1.0 found; 9.9.9 not found | [ ] |
| D2 | tab Bundle batch, Diagnostics | read the newest lookup | `sent: POST /bundle-versions/batch ... auth=present; reply: 200 ...` | [ ] |
| D3 | tab Bundle batch | empty the box<br>press Look up | `HTTP 400 bad_request: the list must hold at least one entry` | [ ] |

## E. Tab Bundle list

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| E1 | tab Bundle list | all fields empty<br>press Search | `Total: N, page 1` and items | [ ] |
| E2 | tab Bundle list | bundle: `novarc-bundle-3rd`<br>stage: `prod`<br>released: click true<br>press Search | `novarc-bundle-3rd:1.1.0` in the list | [ ] |
| E3 | tab Bundle list | stage: `nope`<br>press Search | `HTTP 400 bad_request: stage must be unstable, staging or prod` | [ ] |

## F. Tab Robots

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| F1 | tab Robots | `novarc-data-us-west-2-novai-test:NovAI-1113`<br>press Look up | found; outcome `ok` | [ ] |
| F2 | tab Robots | `novarc-data-us-west-2-novai-test:NO-SUCH-ROBOT`<br>press Look up | Found (0); Not found (1) | [ ] |

## G. Tab Robot search, break and recover

Stay on this tab. The host has no mock robots, and no real robot reports a bundle yet: the total is 0.

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| G1 | tab Robot search | bundle: `novarc-bundle-3rd`<br>press Search | `Total: 0, page 1`<br>`No robot matches.` | [ ] |
| G2 | browser, F12, Network | press Search<br>open the new request: Headers, Response | no `Authorization`, no token | [ ] |
| G3 | terminal | `./catalog-host.sh stop server` | `stopped: novarc-catalog-server.service` | [ ] |
| G4 | tab Robot search | press Search | `Endpoint catalog-dev: the API server cannot be reached; check it with catalog-host.sh status on the laptop.` | [ ] |
| G5 | terminal | `./catalog-host.sh start server` | `started: novarc-catalog-server.service` | [ ] |
| G6 | tab Robot search | press Search | `Total: 0, page 1` | [ ] |
| G7 | terminal: empties the token on the host | `exec_server catalog-dev 'sudo truncate -s 0 /etc/novarc/catalog-web-test/token.jwt'` | one line `Running on catalog-dev` | [ ] |
| G8 | tab Robot search | press Search | `Endpoint catalog-dev: the token was refused; run catalog-host.sh token on the laptop.` | [ ] |
| G9 | terminal | `./catalog-host.sh token` | `host token: created /etc/novarc/catalog-web-test/token.jwt` | [ ] |
| G10 | tab Robot search | press Search | `Total: 0, page 1` | [ ] |
| G11 | terminal | `./catalog-host.sh stop web` | `web test app: stopped` | [ ] |
| G12 | tab Robot search | press Search | `The web test server cannot be reached; check that it is still running.` | [ ] |
| G13 | terminal | `./catalog-host.sh start web` | `web test app: started, open http://catalog-dev/` | [ ] |
| G14 | tab Robot search | press Search | `Total: 0, page 1` | [ ] |

## H. Checks on the host, from the laptop

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| H1 | terminal | `exec_server catalog-dev 'sudo ss -ltn \| grep -E ":(80\|443\|8480) "'` | port 80 on `0.0.0.0`<br>ports 443 and 8480 on `127.0.0.1` only | [ ] |
| H2 | terminal | `exec_server catalog-dev 'sudo ls -l /etc/novarc/catalog-web-test/token.jwt'` | `-rw------- 1 novarc-web-test novarc-web-test` | [ ] |
| H3 | terminal | `exec_server catalog-dev 'sudo grep -rl "PRIVATE KEY" /etc/novarc'` | no file name | [ ] |
| H4 | terminal | `exec_server catalog-dev 'sudo -u novarc-web-test cat /etc/novarc/catalog/DB.secrets'` | `Permission denied` | [ ] |
| H5 | terminal | `./catalog-host.sh logs web --lines 5` | lines like `POST /proxy/robots/search 200 4ms`<br>no text starting with `eyJ` | [ ] |
| H6 | terminal | `exec_server catalog-dev 'sudo reboot'`<br>wait two minutes | the connection closes | [ ] |
| H7 | browser | `http://catalog-dev/`<br>reload: Ctrl+Shift+R | the page opens | [ ] |
| H8 | tab Bundle batch | `novarc-bundle-3rd:1.1.0`<br>press Look up | 1.1.0 found | [ ] |

## I. Remove and install again

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| I1 | terminal | `./catalog-host.sh purge` | `package novarc-catalog-web-test: removed`<br>`package novarc-catalog-server: removed`<br>`package novarc-catalog-sync: removed` | [ ] |
| I2 | terminal | `./catalog-host.sh purge` | three lines, each `already removed` | [ ] |
| I3 | browser | reload: Ctrl+Shift+R | the page does not open | [ ] |
| I4 | terminal | `exec_server catalog-dev 'sudo ls -d /usr/local/share/ca-certificates/novarc-catalog-https.crt /var/lib/novarc-catalog-https'` | two lines, each ending in `No such file or directory` | [ ] |
| I5 | terminal | `./catalog-host.sh install` | last line: `web test app: started, open http://catalog-dev/` | [ ] |
| I6 | terminal | `./catalog-host.sh status; echo "exit $?"` | `exit 0` | [ ] |

## J. Page API

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| J1 | browser, top right | click API | a page `Catalog API: endpoints` | [ ] |
| J2 | page Catalog API | scroll down once | four cards:<br>`POST /bundle-versions/batch`<br>`GET /bundle-versions`<br>`POST /robots/batch`<br>`POST /robots/search`<br>each with Parameters and Errors | [ ] |
| J3 | page Catalog API, first card | open Example request, then Example reply | a request with `novarc-bundle-3rd`, a reply with `found` and `not_found` | [ ] |
| J4 | page Catalog API, top | press Download for Postman (OpenAPI) | the file `catalog-openapi.json` is downloaded; the page stays open | [ ] |
| J5 | page Catalog API | press the back arrow, top left | the four tabs, as you left them | [ ] |

## Not covered here

- Removing the data (`purge --database`): automated tests.
- A token that reaches its 12-hour end: the page shows the same message as G8.

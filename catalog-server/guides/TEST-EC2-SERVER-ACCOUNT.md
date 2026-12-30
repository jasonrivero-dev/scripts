# Test on EC2: server account

- Tick a step when it matches. If not, send its number and what you saw.
- After all steps of [TEST-LAPTOP-SERVER-ACCOUNT](TEST-LAPTOP-SERVER-ACCOUNT.md); it installs the packages built there.
- AWS page first, then one terminal on the laptop, then one browser tab.
- All ticked: say "confirmed".

## A. Open the web page to this laptop's address

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | browser, AWS access portal | open the account `novai-dev`, then EC2<br>region, top right: Oregon | the EC2 dashboard | [ ] |
| A2 | EC2, left menu | Instances, Instances<br>row catalog-dev: click its Instance ID<br>tab Security<br>under Security groups: click the link that starts with sg- | the page of that group, with a tab Inbound rules | [ ] |
| A3 | tab Inbound rules | press Edit inbound rules<br>row HTTP 80, Source: My IP<br>press Save rules | HTTP 80 from your address, ending in `/32`<br>the SSH 22 rules as they were | [ ] |

## B. Update the installed catalog

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | terminal | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| B2 | terminal, takes minutes | `./catalog-host.sh --env dev install; echo "exit $?"` | `created: user novarc-catalog-server`<br>`corrected: /etc/novarc/catalog is root:novarc 751`<br>`created: migrations (2 applied)`<br>`the server runs as novarc-catalog-server and the sync as novarc`<br>`exit 0` | [ ] |
| B3 | terminal | `./catalog-host.sh --env dev install; echo "exit $?"` | no `created` and no `corrected:`<br>`exit 0` | [ ] |
| B4 | terminal, takes minutes: runs a sync | `./catalog-host.sh --env dev status; echo "exit $?"` | `ok novarc-catalog-server.service runs as novarc-catalog-server`<br>`ok novarc-catalog-server cannot read /etc/novarc/catalog/DB.secrets`<br>`ok novarc-catalog-server cannot read /etc/novarc/catalog/catalog.env`<br>`ok novarc-catalog-server.service cannot reach the AWS credentials of the host`<br>`exit 0` | [ ] |

## C. Remove everything, install from zero

C2 deletes the catalog data and the notes of `catalog-dev`; C3 and C4 bring the data back.

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| C1 | terminal | `./api-token.sh --new` | `token: created` | [ ] |
| C2 | terminal, takes minutes | `./installer-e2e.sh --env dev; echo "exit $?"` | no `fail:`<br>`passed` and a number<br>`exit 0` | [ ] |
| C3 | terminal | `./catalog-host.sh --env dev install; echo "exit $?"` | `created: migrations (10 applied)`<br>`the server runs as novarc-catalog-server and the sync as novarc`<br>`exit 0` | [ ] |
| C4 | terminal, takes minutes: runs the first sync | `./catalog-host.sh --env dev status; echo "exit $?"` | the four lines of B4<br>`exit 0` | [ ] |

## D. The page

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| D1 | browser | `http://catalog-dev/`<br>reload: Ctrl+Shift+R | orange banner `Endpoint: catalog-dev (https://localhost)` | [ ] |
| D2 | tab Bundle batch | `novarc-bundle-3rd:1.1.0`<br>press Look up | 1.1.0 found | [ ] |

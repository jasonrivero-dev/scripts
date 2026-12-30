# Test on the laptop: server account

- The catalog server now runs under its own Linux account, `novarc-catalog-server`. It cannot read the passwords of the sync.
- Tick a step when it matches. If not, send its number and what you saw.
- One terminal, plus the browser when an AWS login asks for a code.
- All ticked: say "confirmed".

## A. Update the installed catalog

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | terminal | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| A2 | terminal: frees port 443 | `../novhub-local-stack/cloud-tunnel.sh close --env dev` | for DB and OpenSearch: `Stopping` or `already closed` | [ ] |
| A3 | terminal: frees port 443 | `../novhub-local-stack/cloud-tunnel.sh close --env test` | for DB and OpenSearch: `Stopping` or `already closed` | [ ] |
| A4 | terminal | `ss -Hltn "sport = :443"` | no output | [ ] |
| A5 | terminal, takes minutes | `./cat-ctl.sh build --deb; echo "exit $?"` | `package content: files and modes match (20 files)`<br>`exit 0` | [ ] |
| A6 | terminal, asks for sudo | `./cat-ctl.sh install; echo "exit $?"` | two lines `package: installed ... (created)`<br>`exit 0` | [ ] |
| A7 | terminal | `./cat-ctl.sh aws; echo "exit $?"`<br>a code is shown: confirm it in the browser | each profile: `logged in as novarc` or `already logged in as novarc`<br>`exit 0` | [ ] |
| A8 | terminal | `./local-install.sh; echo "exit $?"` | `created: migrations (2 applied)`<br>`the server runs as novarc-catalog-server and the sync as novarc`<br>`already: https check: https://localhost answers 401 without a token`<br>`exit 0` | [ ] |
| A9 | terminal | `./local-install.sh; echo "exit $?"` | only `already:` lines<br>`exit 0` | [ ] |
| A10 | terminal | `./local-install.sh --check; echo "exit $?"` | `already: novarc-catalog-server.service runs as novarc-catalog-server`<br>no `missing:`<br>`exit 0` | [ ] |

## B. The account and its files

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | terminal | `ps -o user:32= -p "$(systemctl show -p MainPID --value novarc-catalog-server)"` | `novarc-catalog-server` | [ ] |
| B2 | terminal: the refusal is the test | `sudo -u novarc-catalog-server cat /etc/novarc/catalog/DB.secrets` | `Permission denied` | [ ] |
| B3 | terminal: the refusal is the test | `sudo -u novarc-catalog-server cat /etc/novarc/catalog/catalog.env` | `Permission denied` | [ ] |
| B4 | terminal | `./cat-ctl.sh access; echo "exit $?"` | `access: directory: already root:novarc mode 751`<br>`exit 0` | [ ] |
| B5 | terminal | `./api-run.sh --check; echo "exit $?"` | `checks: binary, user, config, public key and env file are in place`<br>`exit 0` | [ ] |

## C. Tests

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| C1 | terminal | `./local-test-db.sh` | `database catalog_test: created` or `already exists` | [ ] |
| C2 | terminal, takes minutes | `./cat-ctl.sh test; echo "exit $?"` | every row `PASS`<br>`exit 0` | [ ] |

## D. Sync and API

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| D1 | terminal | `./cat-ctl.sh ingest` | `not read=0`<br>`ingest: finished (exit 0)` | [ ] |
| D2 | terminal | `./api-token.sh --new` | `token: created` | [ ] |
| D3 | terminal | `./api-client.sh list --url https://localhost --per-page 1` | `HTTP 200 GET /bundle-versions`<br>one bundle | [ ] |
| D4 | terminal | `./api-client.sh list --url https://localhost --no-token` | `HTTP 401 GET /bundle-versions` | [ ] |
| D5 | terminal | `./api-client.sh list --url https://localhost --bundle novarc-bundle-%00` | `HTTP 400 GET /bundle-versions`<br>`bundle must start with the bundle prefix and hold no control character` | [ ] |

## E. Remove everything, install from zero

E1 deletes the catalog data of this laptop; E5 reads it again from S3.

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| E1 | terminal | `./cat-ctl.sh purge --database; echo "exit $?"`<br>`close the browser` is shown: close it completely, repeat this step | `database: removed`<br>`package novarc-catalog-server: removed`<br>`package novarc-catalog-sync: removed`<br>`exit 0` | [ ] |
| E2 | terminal | `./cat-ctl.sh install; echo "exit $?"` | two lines `package: installed ... (created)`<br>`exit 0` | [ ] |
| E3 | terminal | `./cat-ctl.sh config; echo "exit $?"` | `sync config: 9 aws_profile line(s) added`<br>`exit 0` | [ ] |
| E4 | terminal | `./local-install.sh; echo "exit $?"` | `created: migrations (10 applied)`<br>`the server runs as novarc-catalog-server and the sync as novarc`<br>`exit 0` | [ ] |
| E5 | terminal, takes minutes | `./cat-ctl.sh ingest` | `not read=0`<br>`ingest: finished (exit 0)` | [ ] |
| E6 | terminal | `./api-client.sh list --url https://localhost --per-page 1` | `HTTP 200 GET /bundle-versions`<br>one bundle | [ ] |
| E7 | terminal | `./local-test-db.sh` | `database catalog_test: created` | [ ] |
| E8 | terminal | `./cat-ctl.sh status all; echo "exit $?"` | three units `active, enabled`<br>`exit 0` | [ ] |

## F. Tunnels back, only when you need them

The catalog keeps port 443 while it runs.

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| F1 | terminal | `./cat-ctl.sh stop https` | `stopped: novarc-catalog-https.service` | [ ] |
| F2 | terminal | `../novhub-local-stack/cloud-tunnel.sh open --env dev` | `created: tunnel open` or `already open` | [ ] |
| F3 | terminal | `../novhub-local-stack/cloud-tunnel.sh open --env test` | `created: tunnel open` or `already open` | [ ] |

## Not covered here

- The AWS credentials address: it exists only on EC2, [TEST-EC2-SERVER-ACCOUNT](TEST-EC2-SERVER-ACCOUNT.md).
- Start, stop and logs: no change; [TEST-LAPTOP-CATALOG](TEST-LAPTOP-CATALOG.md), steps 14 to 27.

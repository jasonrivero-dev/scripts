# Test on the laptop: release notes and SBOM

- Tick a step when it matches. If not, send its number and what you saw.
- Terminal first, then one browser tab.
- All ticked: say "confirmed".

## A. Install the new version

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | terminal 2 | press Ctrl+C if the page's server still runs | the prompt is back | [ ] |
| A2 | terminal 1 | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| A3 | terminal 1, takes minutes | `./cat-ctl.sh build --deb` | `package content: files and modes match (20 files)` | [ ] |
| A4 | terminal 1, asks for sudo | `./cat-ctl.sh install` | two lines `package: installed ... (created)` | [ ] |
| A5 | terminal 1 | `./cat-ctl.sh aws; echo "exit $?"`<br>a code is shown: confirm it in the browser | `release_notes: 1 table(s) added`<br>`aws ota3-releases-unstable: logged in as novarc` or `already logged in as novarc`<br>`exit 0` | [ ] |
| A6 | terminal 1 | `./local-install.sh; echo "exit $?"` | `created: migrations` or `already: migrations`<br>`exit 0` | [ ] |
| A7 | terminal 1 | `./cat-ctl.sh config; echo "exit $?"` | `already has the release_notes tables`<br>`exit 0` | [ ] |

## B. Tests

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | terminal 1 | `./local-test-db.sh` | `database catalog_test: created` or `already exists` | [ ] |
| B2 | terminal 1, takes minutes | `./cat-ctl.sh test; echo "exit $?"` | every row `PASS`<br>`exit 0` | [ ] |

## C. Sync

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| C1 | terminal 1 | `./cat-ctl.sh ingest` | `release notes 'unstable': 12 entries read`, then `8 stored`, or `8 unchanged` when the timer was first<br>`4 unmatched`: two test entries, `mig-7 7.1.35` and `tig-7 7.0.9` are not in the catalog<br>`not read=0`<br>`ingest: finished (exit 0)` | [ ] |
| C2 | terminal 1 | `./cat-ctl.sh ingest` | `0 stored, 8 unchanged, 0 removed`<br>`changed=0`<br>`ingest: finished (exit 0)` | [ ] |
| C3 | terminal 1: blocks one bucket | `./cat-ctl.sh deny swr-test` | `robot_data:swr-test now uses profile ota3-dev` | [ ] |
| C4 | terminal 1: the error is the test | `./cat-ctl.sh ingest` | one long `[error]` line, right here: `robot data 'swr-test' ... failed: access denied to bucket`<br>`not read: bucket 'novarc-data-us-west-2-swr-test' (profile 'ota3-dev')`<br>`not read=1`<br>lines for cat-prod, novai-prod, novai-test and the release notes as before<br>`ingest: finished (exit 0)` | [ ] |
| C5 | terminal 1: opens it again | `./cat-ctl.sh allow` | `robot_data profiles restored` | [ ] |
| C6 | terminal 1 | `./cat-ctl.sh ingest` | no `[error]` line<br>`not read=0`<br>`ingest: finished (exit 0)` | [ ] |
| C7 | terminal 1 | `./catalog-report.sh` | under `== 7. Last sync runs`: every result `success`<br>the run of C4: failed `1`, error `not read: bucket ...` | [ ] |

## D. Open the page

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| D1 | terminal 1 | `./api-token.sh --new` | `token: created`<br>valid one hour; `the token was refused` later: repeat this step | [ ] |
| D2 | terminal 1, takes minutes | `./web-test/web-test.sh build` | last line ends in `created` or `already` | [ ] |
| D3 | terminal 2: starts the page's server, stays busy | `cd ~/dev/scripts/catalog-server && ./web-test/web-test.sh run` | `listening on http://127.0.0.1:8490 endpoint local https://localhost` | [ ] |
| D4 | browser | `http://127.0.0.1:8490/`<br>reload: Ctrl+Shift+R | green banner `Endpoint: local (https://localhost)` | [ ] |

## E. Tab Bundle batch

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| E1 | tab Bundle batch | `novarc-bundle-3rd:1.1.1`<br>press Look up<br>open SBOM and release notes | author Paolo Mazzon<br>text starts with `Latest release of 3rd-party software for Novarc IPCs.`<br>`No SBOM.` | [ ] |
| E2 | tab Bundle batch | `novarc-bundle-infrastructure:1.6.0-rc1`<br>press Look up<br>open SBOM and release notes<br>scroll the list | `No release notes.`<br>`SBOM, 1427 parts`<br>first part `novarc-license-delivery 0.1.0.20139` | [ ] |
| E3 | tab Bundle batch | `novarc-bundle-3rd:1.1.0`<br>press Look up<br>open SBOM and release notes | `No release notes.`<br>`No SBOM.` | [ ] |

## F. Tab Bundle list

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| F1 | tab Bundle list | bundle: `novarc-bundle-tig-8`<br>press Search<br>under `novarc-bundle-tig-8:8.0.0`: open SBOM and release notes | text starts with `**Release Date:** December 8, 2026`<br>`No SBOM.` | [ ] |

## G. Stop

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| G1 | terminal 2 | press Ctrl+C: stops the page's server | the prompt is back | [ ] |

## Not covered here

- The panel on the tabs Robots and Robot search: automated tests; no real robot reports a bundle yet.
- More than 10 versions with SBOM in one request: B2.
- The installer with a broken AWS profile: [TEST-EC2-RELEASE-NOTES](TEST-EC2-RELEASE-NOTES.md), part D.

# Test on EC2: release notes and SBOM

- Tick a step when it matches. If not, send its number and what you saw.
- After all steps of [TEST-LAPTOP-RELEASE-NOTES](TEST-LAPTOP-RELEASE-NOTES.md).
- AWS page first, then one terminal on the laptop, then one browser tab.
- All ticked: say "confirmed".

## A. AWS: the role reads the table and nothing more (once)

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | browser, AWS access portal | open the account `ota3-releases-unstable`, then IAM, Policies | top right: `630584541354` | [ ] |
| A2 | Policies | search: `catalog-dev-ota3-releases-unstable-read`<br>click its name<br>tab Permissions: press Edit, then JSON | the editor with the present text | [ ] |
| A3 | editor | Ctrl+A, Delete, then paste:<br>`{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["dynamodb:Scan"],"Resource":"arn:aws:dynamodb:us-west-2:630584541354:table/unstable-changelogs"}]}`<br>press Next, then Save changes | the policy is saved | [ ] |

## B. Install and sync

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | terminal | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| B2 | terminal, takes minutes | `./cat-ctl.sh deploy --env dev; echo "exit $?"` | `sync config: 1 release notes table(s) added`<br>`created: migrations` or `already: migrations`<br>`exit 0` | [ ] |
| B3 | terminal | `./catalog-host.sh --env dev install; echo "exit $?"` | `sync config: already has the release notes tables of dev`<br>`exit 0` | [ ] |
| B4 | terminal, takes minutes: runs a sync | `./catalog-host.sh --env dev status; echo "exit $?"` | `ok release notes 'unstable': 12 entries read`, then `8 stored` or `8 unchanged`<br>no line with `not read: `<br>`exit 0` | [ ] |

## C. Tab Bundle batch

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| C1 | browser | `http://catalog-dev/`<br>reload: Ctrl+Shift+R | orange banner `Endpoint: catalog-dev (https://localhost)` | [ ] |
| C2 | tab Bundle batch | `novarc-bundle-3rd:1.1.1`<br>press Look up<br>open SBOM and release notes | author Paolo Mazzon<br>text starts with `Latest release of 3rd-party software for Novarc IPCs.`<br>`No SBOM.` | [ ] |
| C3 | tab Bundle batch | `novarc-bundle-infrastructure:1.6.0-rc1`<br>press Look up<br>open SBOM and release notes | `No release notes.`<br>`SBOM, 1427 parts` | [ ] |

## D. Installer with broken AWS profiles

D2 removes the catalog and its data from `catalog-dev`; D3 and D4 bring them back.

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| D1 | terminal | `./api-token.sh --new` | `token: created` | [ ] |
| D2 | terminal, takes minutes | `./installer-e2e.sh --env dev; echo "exit $?"` | `pass: no profile gives AWS credentials (exit 11)`<br>`pass: one profile without AWS credentials (exit 0)`<br>`pass: one profile without AWS credentials is named`<br>`passed` and a number<br>`exit 0` | [ ] |
| D3 | terminal | `./catalog-host.sh --env dev install; echo "exit $?"` | `sync config: 2 robot data bucket(s) added`<br>`sync config: 1 release notes table(s) added`<br>`exit 0` | [ ] |
| D4 | terminal, takes minutes: runs the first sync | `./catalog-host.sh --env dev status; echo "exit $?"` | `ok release notes 'unstable': 12 entries read`<br>`exit 0` | [ ] |
| D5 | tab Bundle batch | reload: Ctrl+Shift+R<br>`novarc-bundle-3rd:1.1.1`<br>press Look up<br>open SBOM and release notes | the same note as in C2 | [ ] |

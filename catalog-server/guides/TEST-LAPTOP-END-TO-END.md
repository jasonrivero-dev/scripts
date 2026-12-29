# Test on the laptop: end to end

- One command builds, installs, tests and runs the whole catalog on this laptop, in 20 phases. It stops at the first failure.
- Tick a step when it matches. If not, send its number and what you saw.
- One terminal, plus the browser for the AWS login.
- All ticked: say "confirmed".

## A. Run everything

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | terminal | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| A2 | terminal, takes minutes | `./e2e.sh; echo "exit $?"`<br>type your sudo password when asked | `== phase 1/21: prerequisites`<br>the phases follow by themselves | [ ] |
| A3 | terminal, at phase 6 | press Enter at `Press Enter to start the login:` | each profile: `logged in as novarc` or `already logged in as novarc` | [ ] |
| A4 | browser, only when a code is shown | open the address shown<br>confirm the code | the terminal goes on by itself | [ ] |
| A5 | terminal, phases 7 to 20 | wait<br>type your sudo password if asked again | `all selected phases finished` | [ ] |

## B. Read the result

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | terminal, table at the end | read the column RESULT | 20 rows `ok`<br>`installer`: `skipped (--only installer)`, it is the EC2 test<br>`exit 0` | [ ] |
| B2 | terminal | `./cat-ctl.sh status` | `database: reachable, migrations applied`<br>`service: inactive (last result success)`<br>`timer: enabled, active`<br>every aws profile logged in | [ ] |
| B3 | terminal | `./cat-ctl.sh ingest` | `changed=0`<br>`not read=0`<br>`ingest: finished (exit 0)` | [ ] |
| B4 | terminal | `./robot-seed.sh remove` | `remove: synthetic-e2e:SYNTHETIC-1: already removed` | [ ] |

## If a phase fails

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| F1 | terminal | send the lines from `FAILED at phase` to the end | the fix comes back with the command to continue | [ ] |

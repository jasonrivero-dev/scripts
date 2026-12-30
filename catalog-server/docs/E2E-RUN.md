# catalog-sync: end-to-end run on the laptop

## What this tests

`./e2e.sh` installs the prerequisites, sets up the databases, builds, runs the unit and integration tests, builds and installs the package, logs `novarc` in to AWS, adds the `aws_profile` lines to the installed sync config and runs the first real sync and the robot proof (`./robot-seed.sh all`). It never calls `./purge-catalog.sh`.

Before `./e2e.sh`, `./cat-ctl.sh test` runs the five stages (fmt, lint, unit, integration, audit) and shows one PASS/FAIL table. Accepted advisories are in `audit-accepted.txt` in the catalog-server repository.

## Steps

The test to follow, with a checkbox per step, is [TEST-LAPTOP-END-TO-END](../guides/TEST-LAPTOP-END-TO-END.md). The steps below are the reference.

1. Go to the scripts directory.

   ```bash
   cd ~/dev/scripts/catalog-server
   ```

2. List the phases (read-only).

   ```bash
   ./e2e.sh --list
   ```

3. Run everything.

   ```bash
   ./e2e.sh
   ```

   - Enter the sudo password when asked.
   - At phase 6 the script pauses with `Press Enter to start the login`. Press Enter, open the printed URL and confirm the code in the browser. A second confirmation may be asked. One login runs per profile of the sync config that is not logged in: `ota3-dev`, `ota3-prod`, `ota3-releases-unstable` for the release notes and, for the robot data buckets, `swr-test`, `novai-test`, `novai-prod`, `cat-prod`.
   - Phase 8 with a role `catalog` from an earlier run: the installer keeps the existing passwords (`--reset-passwords` is not used); nothing to do by hand.
   - Phase 9 (`test-database`) runs `./local-test-db.sh` before the tests, so the integration stage reads `catalog_test` as the read-only role `catalog_api` with CONNECT already granted. A second run prints `already ...` for what exists.
   - Expected: every phase `ok` in the result table, exit code 0.

4. If a phase fails, the script prints `FAILED at phase X (n/21)` and `continue with: e2e.sh --from X`. Fix the cause, then run:

   ```bash
   ./e2e.sh --from X
   ```

   Options: `--list`, `--from PHASE`, `--only P,Q`, `--yes`. There is no `status` option; use `./cat-ctl.sh status`.

5. Afterwards:

   ```bash
   ./cat-ctl.sh status
   ```

   ```bash
   ./catalog-report.sh
   ```

   Dev interval: `./cat-ctl.sh start --interval 30s`. Default interval: `./cat-ctl.sh start --interval default`. `start` and `stop` only start and stop the units; the package enables the timer at install, and `status` and `start` warn when it is disabled (reinstall the package).

6. Check the daily log file and the `extends rate` lines (feature HUB-130). Migration `0002` ran in phase 11, and `manifest_stored` is not set until a forced run, so the first sync logs `0 of 0` for every stage. Run a forced sync once:

   ```bash
   ./cat-ctl.sh ingest --force
   ```

   - Expected: three lines `extends rate unstable|staging|prod: <n> of <m> components` with the real numbers.

   Run the sync again:

   ```bash
   ./cat-ctl.sh ingest
   ```

   - Expected: no `extends rate` line, because the pairs are unchanged.

   Show the log:

   ```bash
   ./cat-ctl.sh logs
   ```

   - Expected: the file `catalog-sync_<today YYYY-MM-DD>.log` holds all of today's runs, appended. The file mode is 0640. No file is rotated or deleted.

## Phases

| # | Phase | Needs |
|---|-------|-------|
| 1 | prerequisites | sudo |
| 2 | build | |
| 3 | package (`cargo deb`) | |
| 4 | api-keys (signing key pair; [API.md](API.md)) | |
| 5 | laptop-packages (`./cat-ctl.sh install`: both built packages, with the installer `catalog-install`) | sudo |
| 6 | aws (device-code login as `novarc`) | browser |
| 7 | config (appends the missing `[robot_data.<key>]` tables and adds the `aws_profile` lines to `/etc/novarc/catalog/catalog-sync.toml`, backup first) | sudo |
| 8 | laptop-install (`./local-install.sh`: the packaged installer creates the roles, the database, the secrets and env files, and sets up `https://localhost`; [DATABASE.md](DATABASE.md), section 2) | sudo |
| 9 | test-database (`./local-test-db.sh`: `catalog_test` with CONNECT for `catalog_api`) | sudo |
| 10 | access | sudo |
| 11 | migrate | |
| 12 | test-unit (format check, lint and unit) | |
| 13 | test-integration (PostgreSQL `catalog_test`) | |
| 14 | audit (`cargo audit`; accepted advisories from `audit-accepted.txt` in the catalog-server repository) | |
| 15 | ingest (first real sync) | sudo |
| 16 | robot-seed (synthetic robot: `./robot-seed.sh all` seeds, shows, verifies the bundle mapping, removes it) | |
| 17 | api (read API: `./api-e2e.sh` restarts the packaged service, reads the synthetic robot through `POST /robots/batch`, removes the robot) | sudo |
| 18 | trigger (one run through the systemd unit) | sudo |
| 19 | status | |
| 20 | report | |
| 21 | installer (the packaged installer on the catalog host over ssh; wipes it; skipped unless named: `./e2e.sh --only installer`) | host |

7. Check the robot data pass (phase 15 runs it once; the second run and the checks below are manual) (feature HUB-111, migration `0004`). After the artifact passes, a run lists the robot prefixes of each `[robot_data.<key>]` bucket, reads each robot's `NovHealth/software_version.json` and stores the installed packages. Run a sync:

   ```bash
   ./cat-ctl.sh ingest
   ```

   - Expected: one line per bucket, `robot data '<key>': N robot(s) listed, A without a report, R read, S stored, U unchanged, K skipped, F failed, E entries skipped`, for `swr-test`, `novai-test`, `novai-prod` and `cat-prod`. `F` is 0.

   Run it again:

   ```bash
   ./cat-ctl.sh ingest
   ```

   - Expected: `S=0` and `R=0` on every `robot data` line, because no report changed.

   `./cat-ctl.sh ingest --source KEY` skips the robot pass. A bucket whose profile is not logged in or not readable shows `F` above 0 with the error text; log in with `./cat-ctl.sh aws`.

   Phase 16 (`robot-seed`) runs `./robot-seed.sh all`, the proof of the bundle mapping on a synthetic robot (needs the catalog filled by phase 15; the views, the eight checks and what to do on a failure are in [DATABASE.md](DATABASE.md), section 5). The denied-bucket test (`./cat-ctl.sh deny`, `./cat-ctl.sh allow`) is manual: [CAT-CTL.md](CAT-CTL.md), *Robot Mapping Verification Procedure*, step 14.

   Phase 17 (`api`) runs `./api-e2e.sh`: `./api-keys.sh` and `./api-token.sh` (each `already ...` or `created`), `sudo systemctl restart novarc-catalog-server.service` when that unit is active (it is left running; with no active unit the script starts `./api-run.sh` itself and stops it at the end), the synthetic robot, then `./api-client.sh robots synthetic-e2e:SYNTHETIC-1`. Expected: `robots: PASS HTTP 200, synthetic-e2e:SYNTHETIC-1 found with a bundle that is in the catalog`, `server: novarc-catalog-server.service left running`, `api: passed`. It needs the installed packages and the installer run (phases 5 and 8) and the migrations applied (phase 11); on a failure it still removes the robot, and `./robot-seed.sh remove` repairs a leftover robot.

   `./purge-catalog.sh` drops the whole `catalog` database, so the tables `robot`, `robot_snapshot`, `robot_snapshot_entry`, `robot_package_change`, the five views `v_catalog_package`, `v_robot_entry`, `v_robot_bundle`, `v_robot_component`, `v_robot_other_package` and the trigger `robot_changes` go with it. Nothing else is needed there.

8. Test the service under systemd.

   One run through the unit (checks the unit file, the service user and the sandbox, which `ingest` does not):

   ```bash
   ./cat-ctl.sh trigger
   ```

   - Expected: `trigger: service result success (exit 0)` and that run's journal lines; exit code 0. On a failure: `service FAILED (result ..., exit N)` with the journal lines and exit code 1.

   Restart after a change (runs the service again, then starts the timer):

   ```bash
   ./cat-ctl.sh restart
   ```

   - Expected: `service: restarted`, `timer: active`, exit code 0. With a dev interval: `./cat-ctl.sh restart --interval 30s`.

   Stop everything:

   ```bash
   ./cat-ctl.sh stop
   ```

   - Expected: `service: stopped` or `already stopped`, then `timer: stopped` or `already stopped`.

   Look at the timer:

   ```bash
   ./cat-ctl.sh status
   ```

   - Expected: `timer: enabled, active; next: ...; last: ...` and `timer: interval <value> (packaged default)` or `(development override active ...)`.

## Known cases

| Output | Cause | Action |
|--------|-------|--------|
| `postgres_api` test FAIL with `User does not have CONNECT privilege` on `catalog_test` | The `test-database` phase was skipped (`--from test-integration`) after `catalog_test` was recreated. | `./e2e.sh --from test-database`. |
| `laptop-install` phase FAIL with exit `11` | The installer checks the AWS login of the service user last and it is missing. | `./cat-ctl.sh aws` and `./cat-ctl.sh config`, then `./e2e.sh --from laptop-install`. |
| `audit` phase FAIL | `cargo audit --deny warnings` found an advisory that is not in `audit-accepted.txt`. | Send the output to the owner. Each advisory is the owner's decision; accepted ones go in `audit-accepted.txt` with a review-by date. |
| `timer: disabled; the package enables it at install, reinstall the package to fix` | The package enables the timer only at a fresh install; `./cat-ctl.sh` never enables or disables. | Reinstall the package so its postinst enables the timer. `./cat-ctl.sh install` reinstalls only when the built binary differs from the installed one. |
| `robot data '<key>': ... F>0` | The bucket's profile (`swr-test`, `novai-test`, `novai-prod`, `cat-prod`) is not in `~/.aws/config`, not logged in as `novarc`, or the role cannot read the bucket. | The log line names the error. `aws-profiles-setup.sh` creates profiles, `./cat-ctl.sh aws` logs in. |
| No `robot data` line in the `ingest` phase | The installed config has no `[robot_data.<key>]` table, so the sync skips the robot pass silently; or the installed binary is older than the code. | Phase 7 (`config`) appends the missing tables: `./cat-ctl.sh config` (`robot_data: N table(s) added`, or `already has the robot_data tables`). Phase 5 (`laptop-packages`) installs the built package. Then `./e2e.sh --from ingest`. |
| `robot-seed` phase FAIL with `no bundle version with components` | The run in phase 15 stored no bundle version with components. | `./cat-ctl.sh ingest --force`, then `./e2e.sh --from robot-seed`. |
| `robot-seed` phase FAIL with `verify: FAIL ...` | A robot view does not give the expected answer. The synthetic robot is already removed. | Send the output of `./robot-seed.sh all` to the catalog-server session. |
| `member, new login needed` in the access phase | Group membership applies after a new login. | Files in `/etc/novarc/catalog` are read through sudo until then. |
| `not installed: ...` in phase 15 or 17 | The package did not install the users `novarc` and `novarc-catalog-server`, the binary or the config. | The message names what is missing. |

## Requirements outside the scripts

`~/.aws/config` holds `[sso-session novarc]` and the profiles `ota3-dev`, `ota3-prod`, `ota3-releases-unstable`, `swr-test`, `novai-test`, `novai-prod` and `cat-prod` (`aws-profiles-setup.sh`).

## Limit

The aws CLI writes the SSO token cache as 0600 in a 0700 directory. Only `sudo -u novarc` reads it; the scripts do this.
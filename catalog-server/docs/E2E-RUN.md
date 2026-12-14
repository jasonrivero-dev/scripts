# catalog-sync: end-to-end run on the laptop

## What this tests

`./e2e.sh` installs the prerequisites, sets up the databases, builds, runs the unit and integration tests, builds and installs the package, logs `novarc` in to AWS, adds the `aws_profile` lines to the installed sync config and runs the first real sync and the robot proof (`./robot-seed.sh all`). It never calls `./purge-catalog.sh`.

Before `./e2e.sh`, `./build.sh test` runs the five stages (fmt, lint, unit, integration, audit) and shows one PASS/FAIL table. Accepted advisories are in `audit-accepted.txt` in the catalog-server repository.

## Steps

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
   - At phase 11 the script pauses with `Press Enter to start the login`. Press Enter, open the printed URL and confirm the code in the browser. A second confirmation may be asked. One login runs per profile of the sync config that is not logged in: `ota3-dev`, `ota3-prod` and, for the robot data buckets, `swr-test`, `swr-staging`, `novai-test`, `novai-prod`, `cat-prod`.
   - Phase 2 with a role `catalog` from an earlier run: it reuses the password of the earlier secrets file when that still logs in, otherwise it resets the role password and says `reset automatically`. Nothing to do by hand; the password is never printed.
   - Expected: every phase `ok` in the result table, exit code 0.

4. If a phase fails, the script prints `FAILED at phase X (n/17)` and `continue with: e2e.sh --from X`. Fix the cause, then run:

   ```bash
   ./e2e.sh --from X
   ```

   Options: `--list`, `--from PHASE`, `--only P,Q`, `--yes`. There is no `status` option; use `./build.sh status`.

5. Afterwards:

   ```bash
   ./build.sh status
   ```

   ```bash
   ./catalog-report.sh
   ```

   Dev interval: `./build.sh start --interval 30s`. Default interval: `./build.sh start --interval default`. `start` and `stop` only start and stop the units; the package enables the timer at install, and `status` and `start` warn when it is disabled (reinstall the package).

6. Check the daily log file and the `extends rate` lines (feature HUB-130). Migration `0002` ran in phase 4, and `manifest_stored` is not set until a forced run, so the first sync logs `0 of 0` for every stage. Run a forced sync once:

   ```bash
   ./build.sh run --force
   ```

   - Expected: three lines `extends rate unstable|staging|prod: <n> of <m> components` with the real numbers.

   Run the sync again:

   ```bash
   ./build.sh run
   ```

   - Expected: no `extends rate` line, because the pairs are unchanged.

   Show the log:

   ```bash
   ./build.sh logs
   ```

   - Expected: the file `catalog-sync_<today YYYY-MM-DD>.log` holds all of today's runs, appended. The file mode is 0640. No file is rotated or deleted.

## Phases

| # | Phase | Needs |
|---|-------|-------|
| 1 | prerequisites | sudo |
| 2 | database | sudo |
| 3 | access | sudo |
| 4 | migrate | |
| 5 | build | |
| 6 | test-unit (format check, lint and unit) | |
| 7 | test-integration (PostgreSQL `catalog_test`) | |
| 8 | audit (`cargo audit`; accepted advisories from `audit-accepted.txt` in the catalog-server repository) | |
| 9 | package (`cargo deb`) | |
| 10 | install | sudo |
| 11 | aws (device-code login as `novarc`) | browser |
| 12 | config (appends the missing `[robot_data.<key>]` tables and adds the `aws_profile` lines to `/etc/novarc/catalog/catalog-sync.toml`, backup first) | sudo |
| 13 | run (first real sync) | sudo |
| 14 | robot-seed (synthetic robot: `./robot-seed.sh all` seeds, shows, verifies the bundle mapping, removes it) | |
| 15 | trigger (one run through the systemd unit) | sudo |
| 16 | status | |
| 17 | report | |

7. Check the robot data pass (phase 13 runs it once; the second run and the checks below are manual) (feature HUB-111, migration `0004`). After the artifact passes, a run lists the robot prefixes of each `[robot_data.<key>]` bucket, reads each robot's `NovHealth/software_version.json` and stores the installed packages. Run a sync:

   ```bash
   ./build.sh run
   ```

   - Expected: one line per bucket, `robot data '<key>': N robot(s) listed, A without a report, R read, S stored, U unchanged, K skipped, F failed, E entries skipped`, for `swr-test`, `swr-staging`, `novai-test`, `novai-prod` and `cat-prod`. `F` is 0.

   Run it again:

   ```bash
   ./build.sh run
   ```

   - Expected: `S=0` and `R=0` on every `robot data` line, because no report changed.

   `./build.sh run --source KEY` skips the robot pass. A bucket whose profile is not logged in or not readable shows `F` above 0 with the error text; log in with `./build.sh aws`.

   Phase 14 (`robot-seed`) runs `./robot-seed.sh all`, the proof of the bundle mapping on a synthetic robot (needs the catalog filled by phase 13; the views, the eight checks and what to do on a failure are in [DATABASE.md](DATABASE.md), section 5). The denied-bucket test (`./build.sh deny`, `./build.sh allow`) is manual: [BUILD.md](BUILD.md), *Test the robot mapping*, step 14.

   `./purge-catalog.sh` drops the whole `catalog` database, so the tables `robot`, `robot_snapshot`, `robot_snapshot_entry`, `robot_package_change`, the five views `v_catalog_package`, `v_robot_entry`, `v_robot_bundle`, `v_robot_component`, `v_robot_other_package` and the trigger `robot_changes` go with it. Nothing else is needed there.

8. Test the service under systemd.

   One run through the unit (checks the unit file, the service user and the sandbox, which `run` does not):

   ```bash
   ./build.sh trigger
   ```

   - Expected: `trigger: service result success (exit 0)` and that run's journal lines; exit code 0. On a failure: `service FAILED (result ..., exit N)` with the journal lines and exit code 1.

   Restart after a change (runs the service again, then starts the timer):

   ```bash
   ./build.sh restart
   ```

   - Expected: `service: restarted`, `timer: active`, exit code 0. With a dev interval: `./build.sh restart --interval 30s`.

   Stop everything:

   ```bash
   ./build.sh stop
   ```

   - Expected: `service: stopped` or `already stopped`, then `timer: stopped` or `already stopped`.

   Look at the timer:

   ```bash
   ./build.sh status
   ```

   - Expected: `timer: enabled, active; next: ...; last: ...` and `timer: interval <value> (packaged default)` or `(development override active ...)`.

## Known cases

| Output | Cause | Action |
|--------|-------|--------|
| `audit` phase FAIL | `cargo audit --deny warnings` found an advisory that is not in `audit-accepted.txt`. | Send the output to the owner. Each advisory is the owner's decision; accepted ones go in `audit-accepted.txt` with a review-by date. |
| `timer: disabled; the package enables it at install, reinstall the package to fix` | The package enables the timer only at a fresh install; `./build.sh` never enables or disables. | Reinstall the package so its postinst enables the timer. `./build.sh install` reinstalls only when the built binary differs from the installed one. |
| `robot data '<key>': ... F>0` | The bucket's profile (`swr-test`, `swr-staging`, `novai-test`, `novai-prod`, `cat-prod`) is not in `~/.aws/config`, not logged in as `novarc`, or the role cannot read the bucket. | The log line names the error. `aws-profiles-setup.sh` creates profiles, `./build.sh aws` logs in. |
| No `robot data` line in the `run` phase | The installed config has no `[robot_data.<key>]` table, so the sync skips the robot pass silently; or the installed binary is older than the code. | Phase 12 (`config`) appends the missing tables: `./build.sh config` (`robot_data: N table(s) added`, or `already has the robot_data tables`). Phase 10 (`install`) installs the built package. Then `./e2e.sh --from run`. |
| `robot-seed` phase FAIL with `no bundle version with components` | The run in phase 13 stored no bundle version with components. | `./build.sh run --force`, then `./e2e.sh --from robot-seed`. |
| `robot-seed` phase FAIL with `verify: FAIL ...` | A robot view does not give the expected answer. The synthetic robot is already removed. | Send the output of `./robot-seed.sh all` to the catalog-server session. |
| `member, new login needed` in the access phase | Group membership applies after a new login. | Files in `/etc/novarc/catalog` are read through sudo until then. |
| `not installed: ...` in phase 13 or 15 | The package did not install the user `novarc`, the binary or the config. | The message names what is missing. |

## Requirements outside the scripts

`~/.aws/config` holds `[sso-session novarc]` and the profiles `ota3-dev`, `ota3-prod`, `swr-test`, `swr-staging`, `novai-test`, `novai-prod` and `cat-prod` (`aws-profiles-setup.sh`).

## Limit

The aws CLI writes the SSO token cache as 0600 in a 0700 directory. Only `sudo -u novarc` reads it; the scripts do this.

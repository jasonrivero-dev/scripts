# The catalog database: set-up, reports, robot data, purge

This document owns every procedure that touches the PostgreSQL database of the catalog. Building, testing and running the service is in [BUILD.md](BUILD.md); the end-to-end run is in [E2E-RUN.md](E2E-RUN.md).

## 0. How to use this document

Run all commands from `~/dev/scripts/catalog-server`. Tick `[ ]` after each step only when it succeeds.

**Expected** is the output to compare with what the terminal shows. **If it differs** says what to do next. `not verified` means no real output text or result is known in this document.

Every script command starts with `./name.sh`. `report section N` means section N of the output of `./catalog-report.sh`; plain `section N` means a section of this document. A script or a step marked as changing data can create, update or delete catalog data or settings. The purge section is destructive: it deletes all catalog data and rebuild steps fill it again only through `./build.sh run --force`.

## 1. Scripts at a glance

| Script | What it does | Reads only or changes data |
|--------|--------------|----------------------------|
| `./setup-database.sh` | Creates the role and the databases `catalog` and `catalog_test`, the secrets file and the env file. | Changes data (set-up) |
| `./build.sh migrate` | Applies the pending migrations (`sqlx migrate run`). See [BUILD.md](BUILD.md), command `migrate`. | Changes data (schema) |
| `./catalog-report.sh` | Prints what the database holds; `--robot` prints one robot or the robots of a bucket. | Reads only |
| `./robot-seed.sh` | Seeds one synthetic robot, proves the robot views on it, removes it. | Changes only its own synthetic robot |
| `./robot-mock.sh` | Generates mock robot reports and loads them into the bucket `synthetic-mock`; `show`, `verify`, `remove`. | Changes only the robots of `synthetic-mock` with its marker |
| `./setup-api-role.sh` | Creates the read-only role `catalog_api` for the read API. See [API.md](API.md), section 4. | Changes data (set-up) |
| `./purge-catalog.sh` | Drops the databases and the role and removes the tools the installer recorded. | Changes data (removes) |

Settings: `database.conf` (database, role, host, port, secrets and env file), `report.conf` (`REPORT_LIMIT`, `REPORT_ERROR_CHARS`), `robot-seed.conf` (the synthetic robot), `robot-mock.conf` (the mock robots).

## 2. Set up: role and databases, then migrations

Create the PostgreSQL role, databases, secrets and environment files before migrating the schema.

**Needs**

- The PostgreSQL cluster must be running.
- `./install-prerequisites.sh` must have been run first.

**Changes data?**

Yes. This section creates or updates the role, databases, secrets file and environment file, then changes the database schema.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./setup-database.sh --check` | one line per step, `already ...` or `missing`, numbered `[1/7]` to `[7/7]` without `[6/7]` (the login check runs only without `--check`); exit `1` if anything is missing, otherwise `done: role catalog and databases catalog, catalog_test are ready` and exit `0` | A line with `missing`: run step 2. `[1/7] PostgreSQL is not reachable`: run `./install-prerequisites.sh`, or start the `postgresql` service. |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./setup-database.sh` | one line per action, numbered `[1/7]` to `[7/7]`: `created` for what was missing, `already ...` for what exists; `[6/7] login as catalog to catalog over 127.0.0.1:5432: verified`; last line `done: role catalog and databases catalog, catalog_test are ready`; exit `0`. sudo asks for your password only when no sudo session is open | `[1/7] PostgreSQL is not reachable`: run `./install-prerequisites.sh`, or start the `postgresql` service. `role catalog exists but ... has no password for it`: run `./setup-database.sh --reset-password`. `login as catalog failed: the stored password does not match the role`: run `./setup-database.sh --reset-password`. `is not ignored by git`: add the env file to that repository's `.gitignore`. |
| 3 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./setup-database.sh` | the same lines with `already ...` on every one except `[6/7] ... verified`, which is checked on every run; nothing is `created`; exit `0` | A `created` line: something was missing after step 2; send the output. |
| 4 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./build.sh migrate` | `migrations: applied (created)`; again: `migrations: already applied` | `cannot read the migration state` means PostgreSQL is not running or the login is wrong; run `./setup-database.sh --check` |

`./setup-database.sh` creates the PostgreSQL role and database `catalog` on the host cluster (settings in `database.conf`), keeps the password in `/etc/novarc/catalog/DB.secrets` and writes `CATALOG_SYNC_DATABASE__URL` into `/etc/novarc/catalog/catalog.env`. It also creates a second database `catalog_test` (same role, `DB_TEST_NAME`) for the PostgreSQL tests. The group `novarc` and the directory `/etc/novarc/catalog` (root:novarc, mode 750) are created first, with the same names and `--system` as the package postinst; both files are root:novarc mode 640. Files in `/etc/novarc/catalog` are written through sudo and read directly when the login is in the group `novarc`, through sudo otherwise. The password is never on a command line, in SQL text, in the server log or on the screen.

`./build.sh migrate` applies the pending migrations of the `catalog-server` repository with `sqlx migrate run`, using the URL of `catalog.env`. `./build.sh init` runs it too. Migration `0004` creates the robot tables, views and trigger described in section 4. A database from before the robot pass has it pending.

## 3. Fill the catalog

Fill the catalog with the sync, then confirm the data with the report. Only `./build.sh run` fills the catalog.

**Needs**

- The role and databases must be set up.
- Migration `0004` and all pending migrations must be applied.
- A valid AWS login for the configured profiles (`./build.sh status` shows them).

**Changes data?**

Yes. `./build.sh run --force` fills the catalog and is the only script that fills it.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./build.sh run --force` | `run: finished (exit 0)` | An AWS login error: run `./build.sh init` (device-code login, browser confirmation), then this step again. Another error: send the output |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh` | Report section 1 shows rows in `bundle`, `bundle_version`, `bundle_component` and `robot`; report section 8 lists the robot buckets | Empty tables: step 1 did not fill the catalog; run `./build.sh status` and send the output |

The live sync fills the catalog from the configured buckets. `./catalog-report.sh` must show rows in the catalog tables after the sync.

## 4. Look at the data

Use the read-only report for the whole catalog, one bucket or one robot. It also defines the three robot views.

**Needs**

- The catalog must have been filled by `./build.sh run --force`.
- Migration `0004` must be applied for robot data.

**Changes data?**

No. `./catalog-report.sh` uses `SELECT` inside a `READ ONLY` transaction on a read-only session. The password stays in a temporary `0600` password file.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh` | ten sections and exit `0`: `1` row counts per table (including the four robot tables), `2` versions per source key and stage, `3` bundles with their newest version, `4` pairs seen in several sources, `5` artifact state, `6` components, `7` last sync runs, `8` robots per bucket (robots, with snapshot, malformed, snapshots, changes, last check), `9` bundle versions with no components (the count, then every bundle name and version), `10` bundle versions per `build_status` (`-` is a version whose status file was never read). `--limit N` sets the rows of sections 3, 4 and 7 (default `REPORT_LIMIT`) | the report failed: check that PostgreSQL is running ...: run `./setup-database.sh --check`, then `./build.sh migrate`. `relation "robot" does not exist`: run `./build.sh migrate`. `--robot must be BUCKET or BUCKET:ROBOT_ID`: fix the value; exit `2`, nothing runs |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh --robot novai-test` | one row per robot: `robot_id`, `report`, `snapshot_at`, `entries`, `bundles`, `novarc_other`. `--limit N` shows more rows | (0 rows): the bucket value matched no robot. Use a key from the config or copy the full bucket name from report section 8 |
| 3 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh --robot novai-test:ROBOT_ID` | the robot, its bundles (`in_catalog`), the components of each matched bundle (`installed`), the other software (Novarc first, then by name) and the last change records | (0 rows) under Robot means the catalog has no such robot |

`BUCKET` is the key of a `[robot_data.<key>]` table of the repository's `config/catalog-sync.toml` (`swr-test`, `swr-staging`, `novai-test`, `novai-prod`, `cat-prod`) or the full bucket name as the robot table keeps it (`novarc-data-us-west-2-novai-test`). A key is replaced by its bucket name and the line `robot: <key> is the key of the bucket <name>` says so. Any other value, such as `synthetic-e2e`, is used as given. A robot is always `BUCKET:ROBOT_ID`, with a key or a full bucket name. IDs repeat across buckets.

The newest version follows the catalog-server rule: `X.Y.Z` above its `X.Y.Z-rcN`, integers compared; other shapes are counted in `other_shape`, not ordered. Depends differences between sources are not stored per source, so report section 4 shows sha256, file name and size differences only.

The sync reads the installed software of each robot from the robot data buckets and stores it.

| Question | View | Key columns |
|----------|------|-------------|
| Which bundles? | `v_robot_bundle` | `package_name`, `version`, `bundle_name`, `stage_rank`, `released`, `in_catalog` |
| Which components of each matched bundle? | `v_robot_component` | `bundle_name`, `bundle_version`, `package_name`, `pinned_version`, `installed` |
| What other software (not mapped)? | `v_robot_other_package` | `name`, `reported_name`, `version`, `publisher`, `install_date`, `is_novarc` |

- **Bundle matching:** an installed package `novarc-bundle-*` except `novarc-bundle-manager`, matched to the catalog by exact full name and exact version text; `in_catalog` is `false` for an unknown pair.
- **Component pinning:** `installed` is `true` only at the pinned version; a component at another version shows `false` and appears under other software with its real version.
- **Other software:** every installed entry that is neither a bundle nor an installed component, ordered by `is_novarc` descending, then `name`. A robot without a bundle has no bundle and everything here.
- **Short names:** old NovAI robots report short names (`luna`); `v_robot_entry` shows `novarc-luna` when that is a catalog package, unless the same snapshot already lists `novarc-luna`.
- **History:** `robot_snapshot`, `robot_snapshot_entry` and `robot_package_change` (`added`, `removed`, `version_changed`, written by the trigger `robot_changes`; a robot's first snapshot writes none). `v_robot_entry.checked_at` is the last time the report was found, also when it was unchanged.
- **Skipped reports and entries:** a report over 1 MiB, a 0-byte file, or text that is not a JSON array is skipped and logged (`K`). An empty array `[]` is stored as a snapshot with no entries. An entry without a name or version, or with a name or version over 1024 bytes, is skipped and counted in `E`.
- **Config:** the sync reads the buckets from the `[robot_data.<key>]` tables of `/etc/novarc/catalog/catalog-sync.toml`. With no such table it skips the robot pass without a message; `./build.sh config` appends the missing tables from the repository config.
- **Log line per bucket** (from `./build.sh run`): `robot data '<key>': N robot(s) listed, A without a report, R read, S stored, U unchanged, K skipped, F failed, E entries skipped`.

The live test steps are in [BUILD.md](BUILD.md), scenario *Test the robot mapping*.

## 5. Test with a synthetic robot

Seed one synthetic robot, prove the three robot views on it, and remove it.

**Needs**

- `./build.sh run --force` must have run first so the catalog holds bundle versions with components.
- `robot-seed.conf` must define the synthetic robot.

**Changes data?**

Yes. This section creates and removes only the synthetic robot, bucket `synthetic-e2e`, id `SYNTHETIC-1`, and only data with its marker.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-seed.sh all` | seed: synthetic-e2e:SYNTHETIC-1: created (bundle novarc-bundle-<name> <version>, <n> component(s), first 3 at their pinned version); the report with one bundle `in_catalog` `t`, components `installed` `t` for three and `f` for the rest, and the other software (the component at the other version and `novarc-seed-unknown` first with `is_novarc` `t`, then `curl`); eight `verify: PASS` lines; `remove: ... removed`; exit `0` | `no bundle version with components`: the catalog is empty or has no pinned components; run `./build.sh run --force`. A `verify: FAIL` line: send the output of `./robot-seed.sh show` and `./robot-seed.sh verify` to the catalog-server session. The robot is already removed |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh` | Report section 8 has no `synthetic-e2e` row | A `synthetic-e2e` row: run `./robot-seed.sh remove`, then this step again |

No real robot lists a `novarc-bundle-*` package, so the bundle part cannot be seen on real data. `./robot-seed.sh` writes one synthetic robot (bucket `synthetic-e2e`, id `SYNTHETIC-1`, set in `robot-seed.conf`) built from a real catalog bundle version, checks the three views on it, and removes it. Every statement is limited to that bucket and id; the robot carries a marker in `report_etag`, and `remove` deletes only a robot with the marker. A `SEED_BUCKET` that starts with `novarc-data-` is refused.

The seeded snapshot holds `novarc-bundle-<name>` at the chosen version (default: the bundle version with the most components; `--bundle NAME --version V` picks one), the first three components (by package name) at their pinned versions, the next component at another version (`<pinned>+seed`), `curl` (not Novarc) and `novarc-seed-unknown` (Novarc, in no bundle).

| Command | What it does |
|---------|--------------|
| `./robot-seed.sh seed [--bundle NAME] [--version V]` | Creates the robot. `already seeded` when it exists; refuses (exit `1`) a robot with that bucket and id that has no marker. |
| `./robot-seed.sh show` | Runs `./catalog-report.sh --robot synthetic-e2e:SYNTHETIC-1`. |
| `./robot-seed.sh verify` | Eight checks on the views: one matched bundle; three components installed; every other component `installed` false; the component at another version listed as other software with its version; `novarc-seed-unknown` other software with `is_novarc`; `curl` without `is_novarc`; Novarc packages first; no bundle package in other software. Prints `verify: PASS ...` or `verify: FAIL ...` per check; exit `1` if one fails. |
| `./robot-seed.sh remove` | Deletes the robot with its snapshots and change records. `already removed` when gone. |
| `./robot-seed.sh all` | `seed`, `show`, `verify`, `remove`; the robot is removed even when `verify` fails. |

## 6. Test with mock robots of every kind

Generate, load and verify mock robot reports for all four robot kinds, then remove them.

**Needs**

- `jq --version` must print a version.
- The catalog must contain rows in `bundle_version` and `bundle_component`. After a purge, run steps 4 to 6 of section 8 (not steps 1 to 3: they purge).
- The read API may be used only for optional step 10.

**Changes data?**

Yes. It writes files under `.robot-mock/` and writes only mock robots of `synthetic-mock` with the marker; removal deletes only those robots.

No real robot lists a `novarc-bundle-*` package, so the robot views, `./catalog-report.sh --robot` and the read API have nothing to show for a robot with bundles. `./robot-mock.sh` never fills the catalog: it reads the bundle versions that are already there and writes only the mock robots of `synthetic-mock`. It generates reports in the format of the NovSync software version report (a JSON array of `name`, `version`, `publisher` and `install_date`, all strings) in four kinds:

| Kind | Robots (default 200) | Holds |
|------|----------------------|-------|
| One bundle | `MOCK-0001` to `MOCK-0050` | one `novarc-bundle-*` package and its components at their pinned versions |
| Three bundles | `MOCK-0051` to `MOCK-0100` | infrastructure, 3rd and one software bundle, each at its highest released version, with their components |
| No bundle | `MOCK-0101` to `MOCK-0150` | no bundle package; one Novarc component at another version |
| Distro only | `MOCK-0151` to `MOCK-0200` | distro packages only |

`MOCK-0001` has the longest list (`--packages`, default `MOCK_PACKAGES_MAX`, 2000); the others have between `MOCK_PACKAGES_MIN` and that many. The same settings in `robot-mock.conf` give the same files. The files go to `.robot-mock/` (git-ignored); `manifest.tsv` there holds what each robot must show in the views.

`./robot-mock.sh load` writes the robots into the database `catalog`, bucket `synthetic-mock`, ids `MOCK-0001` and up, each with the marker in `report_etag`. `./robot-mock.sh remove` deletes only robots with that bucket and marker. A bucket that starts with `novarc-data-` is refused by every command, so no real robot is read or changed. `./robot-mock.sh --help` lists the commands.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh generate` | `generate: 200 reports written to .robot-mock (...) (created)`; exit `0` | `jq is not installed`: run `sudo apt install jq`, then this step again. `no released bundle version with components`: run `./build.sh run --force`, then this step again. `bundle <name> has no released version`: a name in `MOCK_SOFTWARE_BUNDLES` of `robot-mock.conf` is not in the catalog; send the line to the catalog-server session |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh generate` | `generate: already generated (200 reports in .robot-mock)`; exit `0` | A `created` or `removed` line: the files changed between the two runs; stop and send the output |
| 3 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh load` | `load: created 200 robot(s), already loaded 0`; exit `0` | `have another marker`: a robot in `synthetic-mock` is not a mock robot and nothing was changed; stop and send the line. `is loaded with a different report`: run `./robot-mock.sh remove`, then this step again. `<id> failed: ...`: send the line |
| 4 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh load` | `load: created 0 robot(s), already loaded 200`; exit `0` | Any other count: send the output |
| 5 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh show` | Five rows: `robots 200`, `with 1 bundle 50`, `with 3 bundles 50`, `no bundle, with Novarc packages 50`, `no bundle, without Novarc packages 50` | Other counts: compare with the `MOCK_SHARE_*` keys of `robot-mock.conf` and send the output |
| 6 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh verify` | `verify: PASS 200 robot(s) match the manifest (entries, bundles, installed components, other packages)`; exit `0` | `verify: FAIL <robot> <what>`: send all FAIL lines |
| 7 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh --robot synthetic-mock:MOCK-0001` | Under `== Robot`: `entries` 2000. Under `== Bundles installed`: one row with `in_catalog` `t`. Under `== Components of the matched bundles`: rows with `installed` `t`. Under `== Other software`: the other packages | `(0 rows)` under `== Robot`: step 3 did not run or did not finish |
| 8 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh --robot synthetic-mock:MOCK-0051` | Under `== Bundles installed`: three rows, the bundles infrastructure, 3rd and one software bundle | Fewer rows: send the output |
| 9 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh --robot synthetic-mock --limit 200` | Under `== Robots of the bucket (limit 200)`: 200 rows; `bundles` is `1` for `MOCK-0001` to `MOCK-0050`, `3` for `MOCK-0051` to `MOCK-0100` and `0` for the rest | Other counts or fewer rows: send the output |
| 10 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./api-client.sh robots synthetic-mock:MOCK-0001 synthetic-mock:MOCK-0051 synthetic-mock:MOCK-0101` (optional; needs the read API running, see [API.md](API.md), section 2) | `HTTP 200` and a JSON reply that names `MOCK-0001`, `MOCK-0051` and `MOCK-0101` | `Connection refused`: the API is not running; skip this step or start it as [API.md](API.md), section 2 describes |
| 11 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh remove` | `remove: removed 200 robot(s)`; exit `0` | `have another marker`: nothing was deleted; stop and send the line |
| 12 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./robot-mock.sh remove` | `remove: already removed`; exit `0` | Any other line: send the output |
| 13 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh` | `== 8. Robots per bucket` lists the same five buckets and 216 robots as before step 3, and no `synthetic-mock` row | A `synthetic-mock` row: run `./robot-mock.sh remove` again; if the row stays, send the output |

For another set of robots, run `./robot-mock.sh generate --robots 20 --packages 300`: 20 robots with at most 300 packages each. If robots are already loaded, run `./robot-mock.sh remove` before `./robot-mock.sh load`, because `load` refuses a loaded robot whose report changed. To delete the generated files, delete the folder `.robot-mock/`.

## 7. Script tests

Run each script test against fake system commands on a private `PATH`. None touches a real database.

**Needs**

- The script test files must exist under `tests/`.

**Changes data?**

No. The tests use fake system commands and none touches a real database.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `bash ./tests/setup-database.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `bash ./tests/catalog-report.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |
| 3 | Owner | [ ] | `~/dev/scripts/catalog-server` | `bash ./tests/robot-seed.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |
| 4 | Owner | [ ] | `~/dev/scripts/catalog-server` | `bash ./tests/robot-mock.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |
| 5 | Owner | [ ] | `~/dev/scripts/catalog-server` | `bash ./tests/purge-catalog.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |

They cannot show that the SQL runs on PostgreSQL: `./robot-seed.sh all`, `./robot-mock.sh verify` and `./catalog-report.sh` do.

## 8. Start again from zero

**Warning: this purges all catalog data.** The purge deletes all catalog data, including bundle versions, components, robots and their snapshots. Steps 4 to 6 below rebuild and refill it.

**Needs**

- You accept that all catalog data is deleted. Steps 4 to 6 refill it from the buckets and need a valid AWS login.
- `./install-prerequisites.sh` has run, so its manifest of installed tools exists.

**Changes data?**

Yes. This section removes the configured catalog databases, role, secrets and recorded tools, then rebuilds and refills the catalog.

`./purge-catalog.sh` returns the machine to "nothing installed" for the catalog, as far as it is safe. It removes only what the configuration names (the databases and role of `database.conf`, `/etc/novarc/catalog/DB.secrets`, the value of `ENV_KEY` in `/etc/novarc/catalog/catalog.env`) and the tools that `./install-prerequisites.sh` recorded in its manifest (`MANIFEST_FILE` in `prerequisites.conf`). A tool that was already installed is not in the manifest and is never removed. Dropping the database removes every catalog and robot table, view and trigger in it.

Never touched: other databases and roles (`swrdb_aggr`, `postgres`, templates), the PostgreSQL cluster and its data, the rustup toolchain and `~/.cargo` of the real home, `~/.aws`, `.state/s3-discovery`, the group `novarc`, the directory `/etc/novarc/catalog` and other files in it, the installed package and its `catalog-sync.toml`.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./purge-catalog.sh --check` | each item `present`, `absent`, `kept` or `unknown`; exit `1` while something remains, `0` with `clean` | `unknown` means PostgreSQL could not be queried (stopped, or sudo needs a terminal); nothing is dropped |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./purge-catalog.sh` | the plan, a prompt (type `purge catalog`), one `removed` line per item and `purged: verified` | anything else: exit `1` with the plan of what is left |
| 3 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./purge-catalog.sh --check` | Exit `0` and `clean`; running `./purge-catalog.sh` again prints `already clean` | A line other than `clean`: send the output |
| 4 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./build.sh init` | `init: done` (every step `already ...` or `created`; the AWS device-code login asks for a browser confirmation only if the login has expired) | An error: send the output |
| 5 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./build.sh run --force` | `run: finished (exit 0)` | `run` fails on the AWS login: `./build.sh status` shows the state of both AWS profiles; log in again with `./build.sh init` ([BUILD.md](BUILD.md), *First time on a laptop*, step 1) |
| 6 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./catalog-report.sh` | Report section 1 shows rows in `bundle`, `bundle_version`, `bundle_component` and `robot` (on 2026-12-09: 20, 166, 2016 and 216), and report section 8 lists the five real robot buckets | Empty tables: step 5 did not fill the catalog; run `./build.sh status` and send the output |

`./purge-catalog.sh --yes` skips the `purge catalog` prompt. `./purge-catalog.sh --tool NAME` also removes a cargo or rustup-component tool with no manifest row (for example `sqlx-cli` installed before the manifest existed); apt tools are refused. `./purge-catalog.sh --remove-postgresql` also removes the PostgreSQL packages and service, only those the manifest lists, after a second typed phrase `remove postgresql`. `./purge-catalog.sh --scratch-home DIR` removes a directory made by `./install-prerequisites.sh --scratch-home` (needs its marker file); it refuses the real home, its parents, the scripts repository, `/`, symbolic links and relative paths.

Refusals: `DB_NAME` or `DB_ROLE` set to a protected name, `DB_TEST_NAME` set to a protected name, a secrets or env file that is a symbolic link or is not exactly `CONF_DIR/DB.secrets` or `CONF_DIR/catalog.env`, an apt removal that would also remove other packages.

The full "start again from zero" sequence (stop the service, purge, `init`) is in [BUILD.md](BUILD.md), scenario *Start again from zero*.

Repeatable test loop on a scratch home (system-wide steps are skipped there):

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes` | not verified | not verified |
| 2 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./install-prerequisites.sh --scratch-home "$HOME/scratch-catalog"` | not verified | not verified |
| 3 | Owner | [ ] | `~/dev/scripts/catalog-server` | `./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes` | not verified | not verified |

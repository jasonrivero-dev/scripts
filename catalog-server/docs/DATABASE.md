# The catalog database: set-up, reports, robot data, purge

This document owns every procedure that touches the PostgreSQL database of the catalog. Building, testing and running the service is in [CAT-CTL.md](CAT-CTL.md); the end-to-end run is in [E2E-RUN.md](E2E-RUN.md).

## 0. How to use this document

**Run every command in this document from the directory `~/dev/scripts/catalog-server`:** `cd ~/dev/scripts/catalog-server`. Tick `[ ]` after each step only when it succeeds.

**Expected** is the output to compare with what the terminal shows. **If it differs** says what to do next. `not verified` means no real output text or result is known in this document.

Every script command starts with `./name.sh`. `report section N` means section N of the output of `./catalog-report.sh`; plain `section N` means a section of this document. A script or a step marked as changing data can create, update or delete catalog data or settings. The purge section is destructive: it deletes all catalog data; section 2, then section 3, rebuild it.

## 1. Scripts at a glance

| Script | What it does | Reads only or changes data |
|--------|--------------|----------------------------|
| `./local-install.sh` | Runs the packaged installer on this machine: role and database `catalog`, the read-only role `catalog_api`, the secrets and env files. | Changes data (set-up) |
| `./local-test-db.sh` | Creates the test database `catalog_test` (the installer does not). | Changes data (set-up) |
| `./cat-ctl.sh migrate` | Applies the pending migrations (`sqlx migrate run`). See [CAT-CTL.md](CAT-CTL.md), command `migrate`. | Changes data (schema) |
| `./catalog-report.sh` | Prints what the database holds; `--robot` prints one robot or the robots of a bucket. | Reads only |
| `./robot-seed.sh` | Seeds one synthetic robot, proves the robot views on it, removes it. | Changes only its own synthetic robot |
| `./robot-mock.sh` | Generates mock robot reports and loads them into the bucket `synthetic-mock`; `show`, `verify`, `remove`. | Changes only the robots of `synthetic-mock` with its marker |
| `./purge-catalog.sh` | Drops the databases and the role and removes the tools the installer recorded. | Changes data (removes) |

Settings: `database.conf` (database, role, host, port, secrets and env file), `report.conf` (`REPORT_LIMIT`, `REPORT_ERROR_CHARS`), `robot-seed.conf` (the synthetic robot), `robot-mock.conf` (the mock robots).

## 2. Set up: install, test database, then migrations

Install the packaged catalog (role, database, secrets, env files) and create the test database before migrating the schema.

**Needs**

- The PostgreSQL cluster must be running.
- `./cat-ctl.sh install` must have installed both built packages (it supplies the installer `/opt/novarc/catalog/catalog-install`).
- `./api-keys.sh` must have created the signing key pair (the installer takes the public key).

**Changes data?**

Yes. This section creates or updates the roles, databases, secrets file and environment files, then changes the database schema.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./local-install.sh --check` | the installer lists each phase as `already:` or `missing:`; exit `0` when nothing is missing | `missing:` lines on a fresh machine are expected before step 2; exit `11` names the AWS check (run `./cat-ctl.sh aws` first) |
| 2 | Owner | [ ] | `./local-install.sh` | the installer prints one line per phase and ends with exit `0`; sudo asks for your password | exit `1`/`2`/`3`: the installer's own message names the cause; `refusing`/`missing` from the script means the installer or the public key is absent: run `./cat-ctl.sh install` and `./api-keys.sh` |
| 3 | Owner | [ ] | `./local-install.sh` | the same phases, each `already:`; nothing is created; exit `0` | a phase that is not `already:` was missing after step 2; send the output |
| 3a | Owner | [ ] | `./local-test-db.sh` | `database catalog_test: created`, then `catalog_api created CONNECT`; again: `already exists` and `already has CONNECT` | `cannot ...` names the failing statement; PostgreSQL must be running and the installer must have run |
| 4 | Owner | [ ] | `./cat-ctl.sh migrate` | `migrations: applied (created)`; again: `migrations: already applied` | `cannot read the migration state` means PostgreSQL is not running or the login is wrong; run `./local-install.sh --check` |

`./local-install.sh` runs the installer that the server package carries (`catalog-install`, path `INSTALLER` in `catalog-host.conf`) with the public key made by `./api-keys.sh`. The installer creates the PostgreSQL role and database `catalog` and the read-only role `catalog_api`, keeps their passwords in `/etc/novarc/catalog/DB.secrets` and `API-DB.secrets`, and writes `catalog.env`, `catalog-server.env` and `jwt-public.pem` there (directory root:novarc, mode 751). The group `novarc` reads these files, except `catalog-server.toml` and `catalog-server.env`: only the account `novarc-catalog-server`, which runs the server, reads those two. Passwords are never on a command line, in the log or on the screen. It also sets up `https://localhost` in front of the server and makes this machine and your browsers trust its certificate. The installer checks the AWS login of the service user before it starts the services, so run `./cat-ctl.sh aws` and `./cat-ctl.sh config` first (the order is in [E2E-RUN.md](E2E-RUN.md)).

`./local-test-db.sh` creates the database `catalog_test` (owner `catalog`, name `DB_TEST_NAME` in `database.conf`) for the PostgreSQL tests and grants CONNECT on it to `catalog_api`; the installer does not create it.

`./cat-ctl.sh migrate` applies the pending migrations of the `catalog-server` repository with `sqlx migrate run`, using the URL of `catalog.env`. `./cat-ctl.sh init` runs it too. Migration `0004` creates the robot tables, views and trigger described in section 4.

## 3. Fill the catalog

Fill the catalog with the sync, then confirm the data with the report. Only `./cat-ctl.sh ingest` fills the catalog.

**Needs**

- The role and databases must be set up.
- Migration `0004` and all pending migrations must be applied.
- A valid AWS login for the configured profiles (`./cat-ctl.sh status` shows them).

**Changes data?**

Yes. `./cat-ctl.sh ingest --force` fills the catalog and is the only script that fills it.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./cat-ctl.sh ingest --force` | `ingest: finished (exit 0)` | An AWS login error: run `./cat-ctl.sh init` (device-code login, browser confirmation), then this step again. Another error: send the output |
| 2 | Owner | [ ] | `./catalog-report.sh` | Report section 1 shows rows in `bundle`, `bundle_version`, `bundle_component` and `robot`; report section 8 lists the robot buckets | Empty tables: step 1 did not fill the catalog; run `./cat-ctl.sh status` and send the output |

The live sync fills the catalog from the configured buckets. `./catalog-report.sh` must show rows in the catalog tables after the sync.

## 4. Look at the data

Use the read-only report for the whole catalog, one bucket or one robot. It also defines the three robot views.

**Needs**

- The catalog must have been filled by `./cat-ctl.sh ingest --force`.
- Migration `0004` must be applied for robot data.

**Changes data?**

No. `./catalog-report.sh` uses `SELECT` inside a `READ ONLY` transaction on a read-only session. The password stays in a temporary `0600` password file.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-report.sh` | ten sections and exit `0`: `1` row counts per table (including the four robot tables), `2` versions per source key and stage, `3` bundles with their newest version, `4` pairs seen in several sources, `5` artifact state, `6` components, `7` last sync runs, `8` robots per bucket (robots, with snapshot, malformed, snapshots, changes, last check), `9` bundle versions with no components (the count, then every bundle name and version), `10` bundle versions per `build_status` (`-` is a version whose status file was never read). `--limit N` sets the rows of sections 3, 4 and 7 (default `REPORT_LIMIT`) | the report failed: check that PostgreSQL is running ...: run `./local-install.sh --check`, then `./cat-ctl.sh migrate`. `relation "robot" does not exist`: run `./cat-ctl.sh migrate`. `--robot must be BUCKET or BUCKET:ROBOT_ID`: fix the value; exit `2`, nothing runs |
| 2 | Owner | [ ] | `./catalog-report.sh --robot novai-test` | one row per robot: `robot_id`, `report`, `snapshot_at`, `entries`, `bundles`, `novarc_other`. `--limit N` shows more rows | (0 rows): the bucket value matched no robot. Use a key from the config or copy the full bucket name from report section 8 |
| 3 | Owner | [ ] | `./catalog-report.sh --robot novai-test:ROBOT_ID` | the robot, its bundles (`in_catalog`), the components of each matched bundle (`installed`), the other software (Novarc first, then by name) and the last change records | (0 rows) under Robot means the catalog has no such robot |

`BUCKET` is the key of a `[robot_data.<key>]` table of the repository's `config/catalog-sync.toml` (`swr-test`, `novai-test`, `novai-prod`, `cat-prod`) or the full bucket name as the robot table keeps it (`novarc-data-us-west-2-novai-test`). A key is replaced by its bucket name and the line `robot: <key> is the key of the bucket <name>` says so. Any other value, such as `synthetic-e2e`, is used as given. A robot is always `BUCKET:ROBOT_ID`, with a key or a full bucket name. IDs repeat across buckets.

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
- **Config:** the sync reads the buckets from the `[robot_data.<key>]` tables of `/etc/novarc/catalog/catalog-sync.toml`. With no such table it skips the robot pass without a message; `./cat-ctl.sh config` appends the missing tables from the repository config.
- **Log line per bucket** (from `./cat-ctl.sh ingest`): `robot data '<key>': N robot(s) listed, A without a report, R read, S stored, U unchanged, K skipped, F failed, E entries skipped`.

The live test steps are in [CAT-CTL.md](CAT-CTL.md), scenario *Robot Mapping Verification Procedure*.

## 5. Test with a synthetic robot

Seed one synthetic robot, prove the three robot views on it, and remove it.

**Needs**

- `./cat-ctl.sh ingest --force` must have run first so the catalog holds bundle versions with components.
- `robot-seed.conf` must define the synthetic robot.

**Changes data?**

Yes. This section creates and removes only the synthetic robot, bucket `synthetic-e2e`, id `SYNTHETIC-1`, and only data with its marker.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./robot-seed.sh all` | seed: synthetic-e2e:SYNTHETIC-1: created (bundle novarc-bundle-<name> <version>, <n> component(s), first 3 at their pinned version); the report with one bundle `in_catalog` `t`, components `installed` `t` for three and `f` for the rest, and the other software (the component at the other version and `novarc-seed-unknown` first with `is_novarc` `t`, then `curl`); eight `verify: PASS` lines; `remove: ... removed`; exit `0` | `no bundle version with components`: the catalog is empty or has no pinned components; run `./cat-ctl.sh ingest --force`. A `verify: FAIL` line: send the output of `./robot-seed.sh show` and `./robot-seed.sh verify` to the catalog-server session. The robot is already removed |
| 2 | Owner | [ ] | `./catalog-report.sh` | Report section 8 has no `synthetic-e2e` row | A `synthetic-e2e` row: run `./robot-seed.sh remove`, then this step again |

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

Generate, load and verify mock robot reports for all five robot kinds, then remove them.

**Needs**

- `jq --version` must print a version.
- The catalog must contain rows in `bundle_version` and `bundle_component`. Sections 2 and 3 must have run.
- The read API may be used only for optional step 10.

**Changes data?**

Yes. It writes files under `.robot-mock/` and writes only mock robots of `synthetic-mock` with the marker; removal deletes only those robots.

No real robot lists a `novarc-bundle-*` package, so the robot views, `./catalog-report.sh --robot` and the read API have nothing to show for a robot with bundles. `./robot-mock.sh` never fills the catalog: it reads the bundle versions that are already there and writes only the mock robots of `synthetic-mock`. It generates reports in the format of the NovSync software version report (a JSON array of `name`, `version`, `publisher` and `install_date`, all strings) in five kinds:

| Kind | Robots (default 200) | Holds |
|------|----------------------|-------|
| One bundle | `SWR-0001` to `NovAI-0050` | one `novarc-bundle-*` package and its components at their pinned versions |
| Three bundles | `SWR-0051` to `NovAI-0100` | infrastructure, 3rd and one software bundle, each at its highest released version, with their components |
| No bundle | `SWR-0101` to `NovAI-0150` | no bundle package; one Novarc component at another version |
| Distro only | `SWR-0151` to `NovAI-0196` | distro packages only |
| Windows | `SWR-0197` to `SWR-0200` | the Windows programs of `robot-mock.windows` only |

`SWR-0001` has the longest list (`--packages`, default `MOCK_PACKAGES_MAX`, 2000); the others have between `MOCK_PACKAGES_MIN` and that many, except the Windows robots, which have 15. The same settings in `robot-mock.conf` give the same files. The files go to `.robot-mock/` (git-ignored); `manifest.tsv` there holds what each robot must show in the views.

`./robot-mock.sh load` writes the robots into the database `catalog`, bucket `synthetic-mock`, ids `SWR-<n>` and `NovAI-<n>` in turn, each with the marker in `report_etag`. It first removes the mock robots that are not among the generated reports. `./robot-mock.sh remove` deletes only robots with that bucket and marker. A bucket that starts with `novarc-data-` is refused by every command, so no real robot is read or changed. `./robot-mock.sh --help` lists the commands.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./robot-mock.sh generate` | `generate: 200 reports written to .robot-mock (...) (created)`, or `already generated` when nothing changed; exit `0` | `jq is not installed`: run `sudo apt install jq`, then this step again. `no released bundle version with components`: run `./cat-ctl.sh ingest --force`, then this step again. `bundle <name> has no released version`: a name in `MOCK_SOFTWARE_BUNDLES` of `robot-mock.conf` is not in the catalog; send the line to the catalog-server session |
| 2 | Owner | [ ] | `./robot-mock.sh generate` | `generate: already generated (200 reports in .robot-mock)`; exit `0` | A `created` or `removed` line: the files changed between the two runs; stop and send the output |
| 3 | Owner | [ ] | `./robot-mock.sh load` | `load: created 200 robot(s), already loaded 0`; exit `0` | `have another marker`: a robot in `synthetic-mock` is not a mock robot and nothing was changed; stop and send the line. `is loaded with a different report`: run `./robot-mock.sh remove`, then this step again. `<id> failed: ...`: send the line |
| 4 | Owner | [ ] | `./robot-mock.sh load` | `load: created 0 robot(s), already loaded 200`; exit `0` | Any other count: send the output |
| 5 | Owner | [ ] | `./robot-mock.sh show` | Five rows: `robots 200`, `with 1 bundle 50`, `with 3 bundles 50`, `no bundle, with Novarc packages 50`, `no bundle, without Novarc packages 50` | Other counts: compare with the `MOCK_SHARE_*` keys of `robot-mock.conf` and send the output |
| 6 | Owner | [ ] | `./robot-mock.sh verify` | `verify: PASS 200 robot(s) match the manifest (entries, bundles, installed components, other packages)`; exit `0` | `verify: FAIL <robot> <what>`: send all FAIL lines |
| 7 | Owner | [ ] | `./catalog-report.sh --robot synthetic-mock:SWR-0001` | Under `== Robot`: `entries` 2000. Under `== Bundles installed`: one row with `in_catalog` `t`. Under `== Components of the matched bundles`: rows with `installed` `t`. Under `== Other software`: the other packages | `(0 rows)` under `== Robot`: step 3 did not run or did not finish |
| 8 | Owner | [ ] | `./catalog-report.sh --robot synthetic-mock:SWR-0051` | Under `== Bundles installed`: three rows, the bundles infrastructure, 3rd and one software bundle | Fewer rows: send the output |
| 9 | Owner | [ ] | `./catalog-report.sh --robot synthetic-mock --limit 200` | Under `== Robots of the bucket (limit 200)`: 200 rows; `bundles` is `1` for `SWR-0001` to `NovAI-0050`, `3` for `SWR-0051` to `NovAI-0100` and `0` for the rest | Other counts or fewer rows: send the output |
| 10 | Owner | [ ] | `./api-client.sh robots synthetic-mock:SWR-0001 synthetic-mock:SWR-0051 synthetic-mock:SWR-0101` (optional; needs the read API running, see [API.md](API.md), section 2) | `HTTP 200` and a JSON reply that names `SWR-0001`, `SWR-0051` and `SWR-0101` | `Connection refused`: the API is not running; skip this step or start it as [API.md](API.md), section 2 describes |
| 11 | Owner | [ ] | `./robot-mock.sh remove` | `remove: removed 200 robot(s)`; exit `0` | `have another marker`: nothing was deleted; stop and send the line |
| 12 | Owner | [ ] | `./robot-mock.sh remove` | `remove: already removed`; exit `0` | Any other line: send the output |
| 13 | Owner | [ ] | `./catalog-report.sh` | `== 8. Robots per bucket` lists no `synthetic-mock` row | A `synthetic-mock` row: run `./robot-mock.sh remove` again; if the row stays, send the output |

For another set of robots, run `./robot-mock.sh generate --robots 20 --packages 300`: 20 robots with at most 300 packages each. If robots are already loaded, run `./robot-mock.sh remove` before `./robot-mock.sh load`, because `load` refuses a loaded robot whose report changed. To delete the generated files, delete the folder `.robot-mock/`.

## 7. Script tests

Run each script test against fake system commands on a private `PATH`. None touches a real database.

**Needs**

- The script test files must exist under `tests/`.

**Changes data?**

No. The tests use fake system commands and none touches a real database.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `bash ./tests/local-install.test.sh` | The last line reads `passed N, failed 0` | A `FAIL` line above the last line: send the output |
| 1a | Owner | [ ] | `bash ./tests/local-test-db.test.sh` | The last line reads `passed N, failed 0` | A `FAIL` line above the last line: send the output |
| 2 | Owner | [ ] | `bash ./tests/catalog-report.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |
| 3 | Owner | [ ] | `bash ./tests/robot-seed.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |
| 4 | Owner | [ ] | `bash ./tests/robot-mock.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |
| 5 | Owner | [ ] | `bash ./tests/purge-catalog.test.sh` | The last line reads `passed N, failed 0` (or `N passed, 0 failed`) | A `FAIL` line above the last line: send the output |

They cannot show that the SQL runs on PostgreSQL: `./robot-seed.sh all`, `./robot-mock.sh verify` and `./catalog-report.sh` do.

## 8. Start again from zero

**Warning: this purges all catalog data.** The purge deletes all catalog data, including bundle versions, components, robots and their snapshots. Section 2, then section 3, rebuild and refill it.

**Needs**

- You accept that all catalog data is deleted. Section 3 refills it from the buckets and needs a valid AWS login.
- `./install-prerequisites.sh` has run, so its manifest of installed tools exists.

**Changes data?**

Yes. This section removes the configured catalog databases, role, secrets and recorded tools.

`./purge-catalog.sh` returns the machine to "nothing installed" for the catalog, as far as it is safe. It removes only what the configuration names (the databases and role of `database.conf`, the role `API_ROLE` of `api.conf`, `/etc/novarc/catalog/DB.secrets`, the value of `ENV_KEY` in `/etc/novarc/catalog/catalog.env`) and the tools that `./install-prerequisites.sh` recorded in its manifest (`MANIFEST_FILE` in `prerequisites.conf`). A tool that was already installed is not in the manifest and is never removed. Dropping the database removes every catalog and robot table, view and trigger in it.

Never touched: other databases and roles (`swrdb_aggr`, `postgres`, templates), the PostgreSQL cluster and its data, the rustup toolchain and `~/.cargo` of the real home, `~/.aws`, `.state/s3-discovery`, the group `novarc`, the directory `/etc/novarc/catalog` and other files in it, the installed package and its `catalog-sync.toml`.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./purge-catalog.sh --check` | each item `present`, `absent`, `kept` or `unknown`; exit `1` while something remains, `0` with `clean` | `unknown` means PostgreSQL could not be queried (stopped, or sudo needs a terminal); nothing is dropped |
| 2 | Owner | [ ] | `./purge-catalog.sh` | the plan, a prompt (type `purge catalog`), one `removed` line per item and `purged: verified` | anything else: exit `1` with the plan of what is left |
| 3 | Owner | [ ] | `./purge-catalog.sh --check` | Exit `0` and `clean`; running `./purge-catalog.sh` again prints `already clean` | A line other than `clean`: send the output |

`./purge-catalog.sh --yes` skips the `purge catalog` prompt. `./purge-catalog.sh --tool NAME` also removes a cargo or rustup-component tool with no manifest row (for example `sqlx-cli` installed outside the manifest); apt tools are refused. `./purge-catalog.sh --remove-postgresql` also removes the PostgreSQL packages and service, only those the manifest lists, after a second typed phrase `remove postgresql`. `./purge-catalog.sh --scratch-home DIR` removes a directory made by `./install-prerequisites.sh --scratch-home` (needs its marker file); it refuses the real home, its parents, the scripts repository, `/`, symbolic links and relative paths.

Refusals: `DB_NAME` or `DB_ROLE` set to a protected name, `DB_TEST_NAME` set to a protected name, a secrets or env file that is a symbolic link or is not exactly `CONF_DIR/DB.secrets` or `CONF_DIR/catalog.env`, an apt removal that would also remove other packages.

The full "start again from zero" sequence (stop the service, purge, `init`) is in [CAT-CTL.md](CAT-CTL.md), scenario *Reset and Rebuild From Zero*.

Repeatable test loop on a scratch home (system-wide steps are skipped there):

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes` | not verified | not verified |
| 2 | Owner | [ ] | `./install-prerequisites.sh --scratch-home "$HOME/scratch-catalog"` | not verified | not verified |
| 3 | Owner | [ ] | `./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes` | not verified | not verified |
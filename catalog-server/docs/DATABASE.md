# The catalog database: set-up, reports, robot data, purge

This document owns every procedure that touches the PostgreSQL database of the catalog. Building, testing and running the service is in [BUILD.md](BUILD.md); the end-to-end run is in [E2E-RUN.md](E2E-RUN.md).

Run all commands from `~/dev/scripts/catalog-server`.

---

## 1. Scripts at a glance

| Script | What it does | Changes data? |
|--------|--------------|---------------|
| `setup-database.sh` | Creates the role and the databases `catalog` and `catalog_test`, the secrets file and the env file. | Yes (set-up) |
| `./build.sh migrate` | Applies the pending migrations (`sqlx migrate run`). See [BUILD.md](BUILD.md), command `migrate`. | Yes (schema) |
| `catalog-report.sh` | Prints what the database holds; `--robot` prints one robot or the robots of a bucket. | No (read only) |
| `robot-seed.sh` | Seeds one synthetic robot, proves the robot views on it, removes it. | Only its own synthetic robot |
| `setup-api-role.sh` | Creates the read-only role `catalog_api` for the read API. See [API.md](API.md), section 4. | Yes (set-up) |
| `purge-catalog.sh` | Drops the databases and the role and removes the tools the installer recorded. | Yes (removes) |

Settings: `database.conf` (database, role, host, port, secrets and env file), `report.conf` (`REPORT_LIMIT`, `REPORT_ERROR_CHARS`), `robot-seed.conf` (the synthetic robot).

---

## 2. `setup-database.sh`: role, databases and files

Creates the PostgreSQL role and database `catalog` on the host cluster (settings in `database.conf`), keeps the password in `/etc/novarc/catalog/DB.secrets` and writes `CATALOG_SYNC_DATABASE__URL` into `/etc/novarc/catalog/catalog.env`. It also creates a second database `catalog_test` (same role, `DB_TEST_NAME`) for the PostgreSQL tests. The group `novarc` and the directory `/etc/novarc/catalog` (root:novarc, mode 750) are created first, with the same names and `--system` as the package postinst; both files are root:novarc mode 640. Files in `/etc/novarc/catalog` are written through sudo and read directly when the login is in the group `novarc`, through sudo otherwise. Needs the cluster running (`install-prerequisites.sh` first).

1. See what is missing (changes nothing):

   ```bash
   ./setup-database.sh --check
   ```

   - **Expected:** `already ...` or `missing` per step; exit `1` if anything is missing.

2. Create what is missing:

   ```bash
   ./setup-database.sh
   ```

   - **Expected:** seven numbered lines ending in `verified` for the login check, and `done: role catalog and databases catalog, catalog_test are ready`. It asks for your sudo password once.

3. Run it again:

   ```bash
   ./setup-database.sh
   ```

   - **Expected:** `already ...` on every line and nothing created.

| Result | Meaning | What to do |
|--------|---------|------------|
| `[1/7] PostgreSQL is not reachable` | The cluster is stopped or on another port. | Run `install-prerequisites.sh`, or start the `postgresql` service. |
| `role catalog exists but ... has no password for it` | The role exists and the secrets file does not hold its password. | `./setup-database.sh --reset-password` |
| `login as catalog failed: the stored password does not match the role` | The secrets file and the role disagree. | `./setup-database.sh --reset-password` |
| `is not ignored by git` | The env file is inside a git repository that does not ignore it. | Add it to that repository's `.gitignore`. |

The password is never on a command line, in SQL text, in the server log or on the screen.

---

## 3. Migrations

`./build.sh migrate` applies the pending migrations of the `catalog-server` repository with `sqlx migrate run`, using the URL of `catalog.env`. `./build.sh init` runs it too.

1. Apply:

   ```bash
   ./build.sh migrate
   ```

   - **Expected:** `migrations: applied (created)`; again: `migrations: already applied`.
   - **If it differs:** `cannot read the migration state` means PostgreSQL is not running or the login is wrong; run `./setup-database.sh --check`.

Migration `0004` creates the robot tables, views and trigger described in section 6. A database from before the robot pass has it pending.

---

## 4. `catalog-report.sh`: what the database holds

Read only: `SELECT` inside a `READ ONLY` transaction on a read-only session; the password stays in a temporary `0600` password file.

1. The whole report:

   ```bash
   ./catalog-report.sh
   ```

   - **Expected:** ten sections and exit `0`: `1` row counts per table (including the four robot tables), `2` versions per source key and stage, `3` bundles with their newest version, `4` pairs seen in several sources, `5` artifact state, `6` components, `7` last sync runs, `8` robots per bucket (robots, with snapshot, malformed, snapshots, changes, last check), `9` bundle versions with no components (the count, then every bundle name and version), `10` bundle versions per `build_status` (`-` is a version whose status file was never read). `--limit N` sets the rows of sections 3, 4 and 7 (default `REPORT_LIMIT`).
   - The newest version follows the catalog-server rule: `X.Y.Z` above its `X.Y.Z-rcN`, integers compared; other shapes are counted in `other_shape`, not ordered. Depends differences between sources are not stored per source, so section 4 shows sha256, file name and size differences only.

2. The robots of one bucket. `BUCKET` is the key of a `[robot_data.<key>]` table of the repository's `config/catalog-sync.toml` (`swr-test`, `swr-staging`, `novai-test`, `novai-prod`, `cat-prod`) or the full bucket name as the robot table keeps it (`novarc-data-us-west-2-novai-test`); a key is replaced by its bucket name and the line `robot: <key> is the key of the bucket <name>` says so. Any other value, such as `synthetic-e2e`, is used as given:

   ```bash
   ./catalog-report.sh --robot novai-test
   ```

   - **Expected:** one row per robot: `robot_id`, `report`, `snapshot_at`, `entries`, `bundles`, `novarc_other`. `--limit N` shows more rows.
   - **If it shows `(0 rows)`:** the bucket value matched no robot. Use a key from the config or copy the full bucket name from section 8 of `./catalog-report.sh`.

3. One robot (a robot is always `BUCKET:ROBOT_ID`, with a key or a full bucket name as above; ids repeat across buckets):

   ```bash
   ./catalog-report.sh --robot novai-test:ROBOT_ID
   ```

   - **Expected:** the robot, its bundles (`in_catalog`), the components of each matched bundle (`installed`), the other software (Novarc first, then by name) and the last change records. `(0 rows)` under *Robot* means the catalog has no such robot.

| Result | Meaning | What to do |
|--------|---------|------------|
| `the report failed: check that PostgreSQL is running ...` | No connection, or a migration is pending. | `./setup-database.sh --check`, then `./build.sh migrate`. |
| `relation "robot" does not exist` | Migration `0004` is not applied. | `./build.sh migrate` |
| `--robot must be BUCKET or BUCKET:ROBOT_ID` | The value has other characters than letters, digits, `.`, `_`, `-`. | Fix the value; exit `2`, nothing runs. |

---

## 5. Robot data in the catalog

The sync reads the installed software of each robot from the robot data buckets and stores it. A robot is identified by `BUCKET:ROBOT_ID`.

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

---

## 6. `robot-seed.sh`: prove the bundle mapping on a synthetic robot

No real robot lists a `novarc-bundle-*` package yet, so the bundle part cannot be seen on real data. `robot-seed.sh` writes one synthetic robot (bucket `synthetic-e2e`, id `SYNTHETIC-1`, set in `robot-seed.conf`) built from a real catalog bundle version, checks the three views on it, and removes it. Every statement is limited to that bucket and id; the robot carries a marker in `report_etag`, and `remove` deletes only a robot with the marker. A `SEED_BUCKET` that starts with `novarc-data-` is refused. Run `./build.sh run --force` first so the catalog holds bundle versions with components.

What the seeded snapshot holds:

- `novarc-bundle-<name>` at the chosen version (default: the bundle version with the most components; `--bundle NAME --version V` picks one),
- the first three components (by package name) at their pinned versions,
- the next component at another version (`<pinned>+seed`),
- `curl` (not Novarc) and `novarc-seed-unknown` (Novarc, in no bundle).

| Command | What it does |
|---------|--------------|
| `./robot-seed.sh seed [--bundle NAME] [--version V]` | Creates the robot. `already seeded` when it exists; refuses (exit `1`) a robot with that bucket and id that has no marker. |
| `./robot-seed.sh show` | Runs `catalog-report.sh --robot synthetic-e2e:SYNTHETIC-1`. |
| `./robot-seed.sh verify` | Eight checks on the views: one matched bundle; three components installed; every other component `installed` false; the component at another version listed as other software with its version; `novarc-seed-unknown` other software with `is_novarc`; `curl` without `is_novarc`; Novarc packages first; no bundle package in other software. Prints `verify: PASS ...` or `verify: FAIL ...` per check; exit `1` if one fails. |
| `./robot-seed.sh remove` | Deletes the robot with its snapshots and change records. `already removed` when gone. |
| `./robot-seed.sh all` | `seed`, `show`, `verify`, `remove`; the robot is removed even when `verify` fails. |

1. Run the whole proof:

   ```bash
   ./robot-seed.sh all
   ```

   - **Expected:** `seed: synthetic-e2e:SYNTHETIC-1: created (bundle novarc-bundle-<name> <version>, <n> component(s), first 3 at their pinned version)`; the report with one bundle `in_catalog` `t`, components `installed` `t` for three and `f` for the rest, and the other software (the component at the other version and `novarc-seed-unknown` first with `is_novarc` `t`, then `curl`); eight `verify: PASS` lines; `remove: ... removed`; exit `0`.
   - **If `no bundle version with components`:** the catalog is empty or has no pinned components; run `./build.sh run --force`.
   - **If a `verify: FAIL` line:** send the output of `show` and `verify` to the catalog-server session. The robot is already removed.

2. Check nothing is left:

   ```bash
   ./catalog-report.sh
   ```

   - **Expected:** section 8 has no `synthetic-e2e` row.

---

## 7. `purge-catalog.sh`: back to "nothing installed"

Returns the machine to "nothing installed" for the catalog, as far as it is safe. It removes only what the configuration names (the databases and role of `database.conf`, `/etc/novarc/catalog/DB.secrets`, the value of `ENV_KEY` in `/etc/novarc/catalog/catalog.env`) and the tools that `install-prerequisites.sh` recorded in its manifest (`MANIFEST_FILE` in `prerequisites.conf`). A tool that was already installed is not in the manifest and is never removed. Dropping the database removes every catalog and robot table, view and trigger in it.

Never touched: other databases and roles (`swrdb_aggr`, `postgres`, templates), the PostgreSQL cluster and its data, the rustup toolchain and `~/.cargo` of the real home, `~/.aws`, `.state/s3-discovery`, the group `novarc`, the directory `/etc/novarc/catalog` and other files in it, the installed package and its `catalog-sync.toml`.

1. See what would be removed (changes nothing):

   ```bash
   ./purge-catalog.sh --check
   ```

   - **Expected:** each item `present`, `absent`, `kept` or `unknown`; exit `1` while something remains, `0` with `clean`. `unknown` means PostgreSQL could not be queried (stopped, or sudo needs a terminal); nothing is dropped then.

2. Purge:

   ```bash
   ./purge-catalog.sh
   ```

   - **Expected:** the plan, a prompt (type `purge catalog`), one `removed` line per item and `purged: verified`. Anything else exits `1` with the plan of what is left.

3. Check again:

   ```bash
   ./purge-catalog.sh --check
   ```

   - **Expected:** exit `0` and `clean`. Running the purge again prints `already clean`.

| Option | Effect |
|--------|--------|
| `--yes` | Skips the `purge catalog` prompt. |
| `--tool NAME` | Also removes a cargo or rustup-component tool with no manifest row (for example `sqlx-cli` installed before the manifest existed); apt tools are refused. |
| `--remove-postgresql` | Also removes the PostgreSQL packages and service, only those the manifest lists, after a second typed phrase `remove postgresql`. |
| `--scratch-home DIR` | Removes a directory made by `install-prerequisites.sh --scratch-home` (needs its marker file); refuses the real home, its parents, the scripts repository, `/`, symbolic links and relative paths. |

Refusals: `DB_NAME` or `DB_ROLE` set to a protected name, `DB_TEST_NAME` set to a protected name, a secrets or env file that is a symbolic link or is not exactly `CONF_DIR/DB.secrets` or `CONF_DIR/catalog.env`, an apt removal that would also remove other packages.

The full "start again from zero" sequence (stop the service, purge, `init`) is in [BUILD.md](BUILD.md), scenario *Start again from zero*.

Repeatable test loop on a scratch home (system-wide steps are skipped there):

```bash
./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes
./install-prerequisites.sh --scratch-home "$HOME/scratch-catalog"
./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes
```

---

## 8. Script tests

Each test runs its script against fake system commands on a private `PATH`; none touches a real database.

```bash
bash tests/setup-database.test.sh
bash tests/catalog-report.test.sh
bash tests/robot-seed.test.sh
bash tests/purge-catalog.test.sh
```

- **Expected:** the last line of each reads `passed N, failed 0` (or `N passed, 0 failed`).
- They cannot show that the SQL runs on PostgreSQL: `./robot-seed.sh all` and `./catalog-report.sh` do.

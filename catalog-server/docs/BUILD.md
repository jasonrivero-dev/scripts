# `build.sh`: Build, Test, Run and Control `catalog-sync` Locally

`./build.sh` wraps every step of working with the `catalog-sync` service from the `catalog-server` repository: set-up, migrations, AWS login of the service user, build, test, packaging, install, systemd control, one-off runs and logs.

Run all commands from `~/dev/scripts/catalog-server`:

```bash
./build.sh --help
```

---

## 1. Quick-Start & Common Workflows

Each workflow starts from the state named in its heading.

### First time on a laptop (nothing installed)

1. Run everything that needs no package:

   ```bash
   ./build.sh init
   ```

   - **Expected:** the installer, database, access, migration and AWS steps each end in `already ...` or `created`, then `init: done`. The device-code login asks for a browser confirmation.

2. Build and test:

   ```bash
   ./build.sh build --deb
   ./build.sh test
   ```

   - **Expected:** the package path, then a table where every row is `PASS`.

3. Install and check:

   ```bash
   ./build.sh install
   ./build.sh status
   ```

   - **Expected:** `package: installed novarc-catalog-sync <version> (created)`; status shows the binary, database, service, timer and both AWS profiles.

*(Note: The same sequence with a phase table is automated by `./e2e.sh`; see `docs/E2E-RUN.md`.)*

### Edit, build and test loop

```bash
./build.sh format
./build.sh test
```

- **Expected:** `format: already formatted` (or `formatted`), then the stage table.
- Run one stage with `./build.sh test --stage unit`, or several with `./build.sh test --stage lint --stage audit`.
- If a row is `FAIL`, its failing lines are printed above the table. Fix the cause and run the same command again.

### Try a change directly (without systemd)

```bash
./build.sh build
./build.sh run --source unstable-packages
```

- **Expected:** `run: finished (exit 0)`.

### Try the packaged service under systemd

1. Build, install and trigger one run under systemd:

   ```bash
   ./build.sh build --deb
   ./build.sh install
   ./build.sh trigger
   ```

   - **Expected:** `package: installed ...` or `already installed`, then the journal lines of one run and `service result success (exit 0)`.
   - A failure prints `service FAILED (result R, exit N)` and exits `1`; read the journal lines above it.

2. Run periodically on a fast development timer:

   ```bash
   ./build.sh start --interval 30s
   ./build.sh status
   ```

   - **Expected:** `timer: started (created)` (or `already running`), and `timer: interval 30s (development override active ...)`.

3. Apply changes after updating the package or unit files:

   ```bash
   ./build.sh restart
   ```

   - **Expected:** `daemon-reload (created)` when the unit files changed, `service: restarted`, `timer: active`.

4. Restore the packaged interval and stop:

   ```bash
   ./build.sh start --interval default
   ./build.sh stop
   ```

   - **Expected:** `interval: back to the packaged default (created)`; `service: ... stopped` or `already stopped`, then `timer: stopped`.

### Dependency audit with an accepted advisory

1. Run the audit stage:

   ```bash
   ./build.sh test --stage audit
   ```

   - **Expected:** a `PASS` row. A `FAIL` row prints the advisory ID, crate and title.

2. Accepting an advisory is the owner's decision. Add a line to `audit-accepted.txt` in the `catalog-server` repository (`RUSTSEC-YYYY-NNNN | reason | review-by YYYY-MM-DD`), then run step 1 again:

   - **Expected:** `accepted advisory: RUSTSEC-YYYY-NNNN` in the output and `accepted advisories: 1` in the note.
   - The stage fails again once the review date has passed.

### Start again from zero

`./purge-catalog.sh` returns the machine to "nothing installed" for the catalog, as far as it is safe. `./build.sh` does not call it; run it yourself, then `./build.sh init` rebuilds everything. Full reference: [DATABASE.md](DATABASE.md), section 8.

1. Stop the service and the timer, so nothing runs against the database while it is dropped:

   ```bash
   ./build.sh stop
   ```

   - **Expected:** `service: ... stopped` or `already stopped`, then `timer: stopped`.

2. See what would be removed (changes nothing):

   ```bash
   ./purge-catalog.sh --check
   ```

   - **Expected:** each item `present`, `absent`, `kept` or `unknown`; exit `1` while something remains. `unknown` means PostgreSQL could not be queried; nothing is dropped then.

3. Purge:

   ```bash
   ./purge-catalog.sh
   ```

   - **Expected:** the plan, a prompt (type `purge catalog`), one `removed` line per item and `purged: verified`. It removes the databases `catalog` and `catalog_test` (with every catalog and robot table, view and trigger in them), the role `catalog`, `/etc/novarc/catalog/DB.secrets`, the value of the database URL in `catalog.env`, and the tools `./install-prerequisites.sh` recorded in its manifest. Options: `--yes` skips the prompt, `--tool NAME` also removes a tool with no manifest row, `--remove-postgresql` also removes the PostgreSQL packages the manifest lists (second prompt `remove postgresql`).

4. Check, then start again:

   ```bash
   ./purge-catalog.sh --check
   ./build.sh init
   ```

   - **Expected:** `clean` and exit `0`; then the `init` output of *First time on a laptop*. `init` applies every migration to the new database, including `0004`.

What stays, on purpose: the installed package and its `/etc/novarc/catalog/catalog-sync.toml`, the group `novarc`, `/etc/novarc/catalog`, the service user's AWS directory and its logins, `~/.aws`, the PostgreSQL cluster, and the repository checkout. Log `novarc` out of AWS with `./build.sh logout` if you want the logins gone too. No script removes the installed package; the sync config keeps its `aws_profile` lines, so `./build.sh config` reports `already has the aws_profile lines` afterwards.

### Test the robot mapping

**Prerequisites:** package installed, `./build.sh init` done, and profiles `swr-test`, `swr-staging`, `novai-test`, `novai-prod`, `cat-prod` present in `~/.aws/config`. Steps 1 to 11 are also run by `./e2e.sh` (phases `build`/`package`, `install`, `migrate`, `aws`, `run`, `robot-seed`, `report`; see [E2E-RUN.md](E2E-RUN.md)); steps 12 to 15 are manual. The views, rules and the report options used below are in [DATABASE.md](DATABASE.md), sections 4 and 5.

Run the steps in order. If a result differs, send that step's output to the `catalog-server` session.

| # | Command | Expected | Proves |
|---|---------|----------|--------|
| 1 | `./build.sh test` | Every row `PASS`; the integration row includes `postgres_robot_formats` and `postgres_robot_views`, the seeded-data proof of the bundle mapping, the `installed` flags and the other-software section | C20, mapping tests |
| 2 | `./build.sh build --deb` | Both package paths printed; `binary: built` or `already up to date`; the `package content:` lines of the server package | the installed binary is the current code |
| 3 | `./build.sh install` | per package `package: installed <package> <version> (created)`, or `already installed` when the package and the binary match the built ones | the robot pass exists in the installed binary |
| 4 | `./build.sh migrate` | `migrations: applied (created)`; again: `already applied` | schema, views, trigger |
| 5 | `./build.sh aws` | `robot_data: 5 table(s) added ... (created; backup ...)` (or `already has the robot_data tables`), then `sync config: N aws_profile line(s) added` (or `already has`), then each robot profile `logged in as novarc` (confirm the device codes). The `config` step inside `aws` adds the five `[robot_data.<key>]` tables when the installed file lacks them (an installed file from before the robot pass does) | C22 |
| 6 | `./build.sh run` | One `robot data '<key>': ...` line per bucket, `F` 0, `S` = robots with a report minus `K`; `run: finished (exit 0)`. **No `robot data` line at all:** the installed config has no `[robot_data.<key>]` table (the sync then skips the robot pass silently) or the installed binary is old. Run `./build.sh config` (expect `robot_data: ... table(s) added`, or `already has the robot_data tables`), `./build.sh install` (expect `already installed` only when the binary matches the built one), then `./build.sh status` and run again | C1, C2, C6, C7, C7a, C21 |
| 7 | `./build.sh run` | `S=0`, `R=0` on every bucket; `U` = first run's `S` | C3 |
| 8 | `./catalog-report.sh` | Section 8: `robots` = `snapshots` = first run's `S`; `changes` 0 | C4, C5 baseline |
| 9 | `./catalog-report.sh --robot novai-test` (a `[robot_data.<key>]` key; the log line `robot: novai-test is the key of the bucket novarc-data-us-west-2-novai-test` shows the bucket it stands for; the full bucket name works too) | Robot list: `snapshot_at`, `entries`, `bundles`, `novarc_other` | C2 |
| 10 | `./robot-seed.sh all` (needs the catalog filled by step 6; if `no bundle version with components`, run `./build.sh run --force` first) | `created`; `show` with one bundle `in_catalog` `t`, components `installed` `t` for three and `f` for the rest, other software with `novarc-seed-unknown` first, then `curl`; eight `verify: PASS`; `removed`; exit 0. Same as the `robot-seed` phase of `./e2e.sh` | C11 to C14, C16, C19 |
| 11 | `./catalog-report.sh` | Section 8 has no `synthetic-e2e` row | cleanup |
| 12 | `./catalog-report.sh --robot novai-test:ID` and `--robot swr-test:ID` (ID from step 9; key or full bucket name) | Bundles `(0 rows)`; `luna` shows as `novarc-luna` (`reported_name` `luna`); Windows entries `is_novarc` `f` | C10, C14, C15, C17 |
| 13 | After a robot's report changed: `./build.sh run`, then `./catalog-report.sh --robot BUCKET:ID` | Change rows `added`, `removed` or `version_changed` | C5 |
| 14 | `./build.sh deny swr-test`, `./build.sh run`, then `./build.sh allow` and `./build.sh run` (manual: it breaks a bucket on purpose, so `./e2e.sh` does not run it) | `deny: robot_data:swr-test now uses profile ota3-dev`; the `swr-test` line shows `F` above 0 with the access error and `swr-test` as bucket; the other four buckets print normally; `run: failed (exit` non-zero. After `allow` the next run is clean (`F` 0, exit 0) | C9 |
| 15 | After NovSync PR 19 merges: repeat 6 and 12 on a robot with a `novarc-bundle-*` package | Bundle `in_catalog` `t` (`f` for an unknown pair); `installed` per pinned version | C11 on real data |

- **Step 14 (denied bucket):** `deny` puts `ROBOT_DENY_PROFILE` (`ota3-dev`) on one `[robot_data.<key>]` table of the installed config; the other tables keep their profiles, so only that bucket is denied. If the `swr-test` line shows no error, `ota3-dev` can read that bucket: repeat with `./build.sh deny swr-test --profile P` using another profile of the sync config. Always finish with `./build.sh allow`. `./build.sh logout` is not suitable here: it logs out every profile, so every bucket fails.
- **C22 (read access only)** has no manual step: `S3ObjectStore` has only `head`, `get`, `list` and `list_prefixes`, so the sync cannot write an object.
- **`./robot-seed.sh` standalone steps:** `seed`, `show`, `verify`, `remove`. `seed` refuses an existing robot without the seed marker; change `SEED_BUCKET` in `robot-seed.conf`.
- **Common scenario failures:**
  - `relation "robot" does not exist` means step 4 (`./build.sh migrate`) did not run.
  - `no bundle version with components` means run `./build.sh run --force`.

---

## 2. Command Overview

| Category | Command | Summary |
|----------|---------|---------|
| **Setup & Auth** | `init` | Full first-time bootstrap (`./install-prerequisites.sh`, `./setup-database.sh`, `access`, `migrate`, `config`, `aws`). |
| | `access` | Check `novarc` user/group membership and `/etc/novarc/catalog` permissions/ACLs. |
| | `migrate` | Apply pending PostgreSQL migrations via `sqlx migrate run`. |
| | `config` | Inject laptop `aws_profile` lines (including `[robot_data.<key>]`) into `/etc/novarc/catalog/catalog-sync.toml`. |
| | `aws` | Run `config`, create `/var/opt/novarc/.aws`, and perform SSO device-code login as `novarc`. |
| | `logout` | Log `novarc` out of AWS: removes the cached SSO tokens and credentials of every profile. |
| | `deny KEY [--profile P]` | Denied-bucket test: put profile `P` (default `ROBOT_DENY_PROFILE`) on `[robot_data.KEY]` of the installed config. |
| | `allow` | Put the `[robot_data.<key>]` profiles of the repository config back. |
| **Build & Quality** | `format` | Format workspace code with `cargo fmt`. |
| | `build [--deb]` | Build release workspace binary (and both `.deb` packages with `--deb`, then the content check of the server package). |
| | `test [--stage S]...` | Run `fmt`, `lint`, `unit`, `integration` (including robot tests) and `audit` stages. |
| | `install` | Install or reinstall the newest `.deb` of each package from `target/debian`. |
| **Run & Service** | `status` | Show binary, database/migrations, systemd service, timer and AWS login state. |
| | `run [--force] [--source KEY]` | Run installed binary directly as `novarc` without systemd (includes robot data pass unless `--source` is set). |
| | `trigger` | Run `novarc-catalog-sync.service` once through systemd and print its journal output. |
| | `start [--interval V]` | Start the systemd timer (optionally setting `30s`, `1min`, or `default` override). |
| | `restart [--interval V]` | Restart the service (waiting for completion) and ensure the timer is active. |
| | `stop` | Stop the service first, then stop the timer. |
| | `logs [options]` | View or follow the latest daily log file and systemd journal. |
| **Deployment** | `deploy` | Placeholder (`deploy: on hold`); EC2 deployment is not part of this script yet. |

---

## 3. Command Reference

### Setup, Database & AWS Authentication

#### `init`
`./build.sh init` runs, in order: `./install-prerequisites.sh`, `./setup-database.sh`, `access`, `migrate`, then the AWS steps (`config`, `aws`). It stops at the first failure. Ends with `init: done`. Takes no options.

#### `access`
`./build.sh access` checks the `novarc` group and the owner's access to the novarc files:

- **User `novarc`:** `already exists`, or `not yet (the package creates it)`.
- **Group `novarc`:** must exist (`./setup-database.sh` creates it); exit `1` if missing.
- The owner is added to the group when missing (`created`). A `new login needed` warning means the group applies to new sessions only; files are read through `sudo` until then.
- For `/etc/novarc/catalog`, `DB.secrets` and `catalog.env`: checks owner, group, mode and extended ACLs. Reports a wrong mode or an ACL mask that removes group read. It never changes them.

#### `migrate`
`./build.sh migrate` applies the pending database migrations with `sqlx migrate run` using the URL of `catalog.env`. Prints `migrations: already applied` or `migrations: applied (created)`; verifies that none stay pending.

#### `config`
`./build.sh config` adds the `aws_profile` lines of the repository's `config/catalog-sync.toml` to the installed `/etc/novarc/catalog/catalog-sync.toml`:
- `ota3-dev` on `unstable-packages` and `artifacts.dev`
- `ota3-prod` on `staging-packages`, `prod-packages` and `artifacts.prod`
- Each `[robot_data.<key>]` table gets `aws_profile = "<key>"` as its profile name, matched by the id `robot_data:<key>`.
- Before the profile lines, every `[robot_data.<key>]` table of the repository config that the installed file lacks is appended with its `bucket` and `aws_profile` (a file from before the robot pass has none, and the sync then skips the robot pass silently). Prints `robot_data: N table(s) added to ... (created; backup ...)`, or `already has the robot_data tables`.

Behavior:
- A backup `catalog-sync.toml.bak-<UTC time>` is written first; the file stays `root:novarc` mode `0640`.
- No other line changes. A source that already has a different `aws_profile` keeps it and is reported as `left as it is`.
- Prints `already has the aws_profile lines` when nothing is missing.
- Installed file not present yet: `deferred`, exit `0`. Repository config missing, or the installed file without a `source`, `artifacts` or `robot_data` table: exit `1`.
- Laptop only. On EC2 the file keeps no `aws_profile` lines (instance role).
- `init`, `aws`, `start`, `restart`, `trigger` and `run` run this step automatically before their AWS steps.

#### `aws`
`./build.sh aws` prepares and logs in the service user:

1. Adds the `aws_profile` lines to the installed sync config (the `config` step).
2. Creates `/var/opt/novarc/.aws` (owner `novarc:novarc`, mode `770`, config `660`) with the SSO session and the profiles copied from your own `~/.aws/config`. Nothing else in `/var/opt/novarc` is touched; a home directory that `novarc` or the group cannot traverse is reported, not fixed.
3. Runs the device-code login as `novarc` once per profile in the sync config that is not logged in: open the printed URL in a browser and confirm the code.

A profile that is already logged in prints `already logged in as novarc` and no login is started.

#### `logout`
`./build.sh logout` logs the service user out of AWS: it runs `aws sso logout` as `novarc`, which removes the cached SSO tokens and temporary credentials of every profile, not of one (the profiles share one SSO session). Takes no options.

- Prints `logout: novarc: logged out of every profile (<profiles>) (created); ./build.sh aws logs in again`, after checking each profile of the sync config.
- Prints `already logged out of every profile` when no profile is logged in; nothing is run.
- User `novarc` not there yet: `nothing to log out`, exit `0`.
- Log in again with `./build.sh aws` (confirm the device codes).

#### `deny`
`./build.sh deny KEY [--profile P]` is for the denied-bucket test. It sets `aws_profile` of `[robot_data.KEY]` in the installed `/etc/novarc/catalog/catalog-sync.toml` to `P` (default `ROBOT_DENY_PROFILE`, `ota3-dev`), so that one bucket is read with a role that has no access to it. The other tables keep their profiles.

- A backup `catalog-sync.toml.bak-<UTC time>` is written first; the file stays `root:novarc` mode `0640`; no other line changes.
- Prints `deny: robot_data:KEY now uses profile P (created; backup ...); run, then ./build.sh allow`, or `already uses profile P` when it is set.
- Refused (exit `1`, nothing written): no `[robot_data.KEY]` table in the installed file, `P` not a profile of the repository sync config, `P` the bucket's own profile, or the installed file not present. A missing key, two keys or a bad character exits `2`.
- `./build.sh config` and `run` leave the denied profile as it is (`left as it is`); only `allow` puts it back.

#### `allow`
`./build.sh allow` sets every `[robot_data.<key>]` profile of the installed config back to the one in the repository's `config/catalog-sync.toml`. Takes no options.

- Backup first; no other line changes.
- Prints `allow: robot_data profiles restored from the repository config (created; backup ...)`, or `already as in the repository config`.

---

### Build, Code Quality & Packaging

#### `format`
`./build.sh format` runs `cargo fmt` over the workspace. Prints `format: already formatted` when nothing changes, `format: formatted` when it rewrote files. Takes no options.

#### `build`
`./build.sh build [--deb]` runs `cargo build --workspace --release`. Prints `binary: built` or `binary: already up to date`. With `--deb` it then runs `cargo deb` for the sync package and for the server package, prints both package paths, and checks the content of the server package (see below). Any other option exits `2`.

**Content check of the server package** (after `--deb`; any failed line exits `1`):

| Check | Output on success |
|-------|-------------------|
| `dpkg-deb -c` lists exactly the files and modes of the `SERVER_DEB_FILE` rows, and nothing else | `package content: files and modes match (3 files)` |
| Each script of `SERVER_DEB_SCRIPTS` is in the package and `sh -n` passes on it | `package content: postinst present, sh -n passes`, then the same for `postrm` |
| No file is named like a `SERVER_DENY_NAME` pattern and no file except the binary holds a `SERVER_DENY_TEXT` string | `package content: no denied file name or text` |

#### `test`
`./build.sh test [--stage S]...` runs the stages in this order and prints one PASS/FAIL table (`RESULT STAGE PASSED FAILED IGNORED NOTE`). Exits `1` when any row failed; the other stages still run. Without `--stage` all stages run. `--stage` can be given several times.

| Stage | Runs |
|-------|------|
| `fmt` | `cargo fmt --all -- --check` |
| `lint` | `cargo clippy --workspace --all-targets -- -D warnings` |
| `unit` | `cargo test --workspace --lib --bins` |
| `integration` | `cargo test --workspace --test '*'`; the PostgreSQL tests use the database `catalog_test` (URL from `catalog.env` with the database name swapped in). Without a test database name the PostgreSQL tests are skipped and the note says so. When `./setup-api-role.sh` has stored the password of the read-only role, the stage also gets `CATALOG_API_TEST_DATABASE_URL` (the same URL with that role's login) and the note says `read-only role catalog_api on`; otherwise it says `read-only role test skipped`. See [API.md](API.md), section 4. |
| `audit` | `cargo audit --deny warnings` with every accepted advisory passed as `--ignore`. |

- **Progress:** while a stage runs, one line per test target says `integration: <target> ... started` and `integration: <target> ... ok (N s)` (or `FAILED`); a target that prints nothing for `PROGRESS_HEARTBEAT_SECONDS` gets `integration: <target> ... still running (N s)`. The table stays at the end. The lines hold names and seconds only, never a URL or a password. The performance test `postgres_api_perf` takes 4 to 6 minutes.
- **Sudo prompt:** before the integration stage, `test` prints `reading the database passwords from /etc/novarc/catalog for the integration stage (sudo may ask for your password)`. That read (the env file and, for the read-only role test, `API-DB.secrets`, both root:novarc 0640) goes through sudo when your login is not yet in the group `novarc`; `./build.sh access` shows whether it is.
- **Failures:** a failed stage prints the `failures:` block of cargo (test names and panic messages), then the matching lines.
- **One test target:** `./build.sh test --stage integration --only <target> [--nocapture]` runs `cargo test -p <ONLY_CRATE> --test <target>` (with `-- --nocapture` when given) with the same two database URLs as the stage, passed through the environment only, and shows cargo's full output as it comes. Use it for the output of one test, for example the p95 times of `postgres_api_perf`. `--only` works with `--stage integration` alone.
- **Robot integration coverage:** The `integration` stage includes the robot tests `postgres_robot_formats` (old, new and Windows reports through the real pass) and `postgres_robot_views` (the bundle mapping, the `installed` flags and the other-software section on seeded data). They are the proof of the bundle part until real robots list a `novarc-bundle-*` package.
- **Counts & failure output:** The counts of the `unit` and `integration` rows are summed from the `test result` lines. A failing stage prints its failing test names or error lines.
- **Accepted advisories (`audit-accepted.txt`):** Listed in `audit-accepted.txt` in the `catalog-server` repository, one per line: `RUSTSEC-YYYY-NNNN | reason | review-by YYYY-MM-DD`; blank lines and lines starting with `#` are ignored. A missing file means none are accepted. Each accepted advisory is printed in the audit output and counted in the table note. A malformed entry, or one whose review date has passed, fails the stage and `cargo audit` is not run. There is no other way to suppress an advisory. `cargo audit` fetches the RustSec database, so it needs network access.

#### `install`
`./build.sh install` installs the newest `.deb` of each package (`PACKAGE_NAME` and `SERVER_PACKAGE_NAME`) in `target/debian` with `sudo apt-get install`, one package after the other:

- `package: already installed (<package> <version>)` per package when its version and its binary both match the built ones.
- Same version but a different binary: that package is reinstalled (`--reinstall`).
- No `.deb` of a package: exit `1` with `no <package> package` and the hint to run `build --deb`.

---

### Execution, Systemd Control & Observability

#### `status`
`./build.sh status` prints, one line each:

- Binary built or not.
- Database reachable and migrations applied or pending.
- Service state and last result; a failed last run is shown as `last run FAILED`.
- Timer: enabled state (a disabled timer is warned about), active state, next and last run, and the interval with its source (`packaged default` or `development override active`).
- AWS login of `novarc` per profile.

Missing pieces are reported as `not installed` or `not logged in`; the exit code is `0`.

#### `run`
`./build.sh run [--force] [--source KEY]` runs a one-off sync as `novarc` without systemd: `/opt/novarc/catalog/catalog-sync --config /etc/novarc/catalog/catalog-sync.toml`. The environment is empty except `HOME=/var/opt/novarc`, `PATH` from `RUN_PATH` and the variables of `catalog.env`.

- Only `--force` and `--source KEY` are passed to the binary; `KEY` may contain letters, digits, `.`, `_` and `-`. Anything else exits `2`.
- Runs the AWS steps first.
- Prints `not installed` (exit `1`) when the binary, the user `novarc` or the installed config is missing, or when `catalog.env` has no database URL.
- Prints `run: finished (exit 0)` or `run: failed (exit N)`; the exit code is the binary's.
- **Robot data pass:** After the artifact passes, the binary reads the robot data: for each `[robot_data.<key>]` bucket of the sync config (`swr-test`, `swr-staging`, `novai-test`, `novai-prod`, `cat-prod`) it lists the robot prefixes, reads `<robot id>/NovHealth/software_version.json` and stores the installed packages.
  - Prints one log line per bucket: `robot data '<key>': N robot(s) listed, A without a report, R read, S stored, U unchanged, K skipped, F failed, E entries skipped`.
  - `--source KEY` skips this pass.
  - A report over `1 MiB`, a 0-byte file, or text that is not a JSON array is skipped and logged (`K`). An empty array `[]` is stored as a snapshot with no entries. An entry without a name or version, or with a name or version over 1024 bytes, is skipped and counted in `E`.
  - A bucket that cannot be read fails only itself: its line shows `F` above `0`, the other buckets still print their line and the run exits non-zero. See *Test the robot mapping* under Section 1.

#### `trigger`
`./build.sh trigger` runs the service once through systemd: AWS steps, reload check, `reset-failed`, then `systemctl start novarc-catalog-sync.service`, which waits for the one-shot to end (and joins a run already in progress).

- Prints the journal lines of that run only (`journalctl _SYSTEMD_INVOCATION_ID=<id>`) and one result line: `service result success (exit 0)`, or `service FAILED (result R, exit N)` with exit `1`.
- The timer is not touched.
- Checks the unit file, the service user and the sandbox settings, which `run` does not (because `run` starts the binary directly).

#### `start`
`./build.sh start [--interval V]` starts the timer; `V` is `30s`, `1min` or `default`.

1. Runs the AWS steps (login as `novarc`).
2. With `--interval`, writes or removes the drop-in under `/run/systemd/system/novarc-catalog-sync.timer.d`: the text goes to a temp file, is installed as `root:root` `0644` and renamed into place, then `daemon-reload`. `default` deletes the drop-in. A reboot clears it. Prints `already 30s` or `already the packaged default` when nothing changes.
3. Runs `daemon-reload` when systemd reports changed unit files.
4. Warns when the timer is not enabled. The package enables it at install; this script never enables or disables a unit.
5. Clears a failed service state (`reset-failed`), then starts the timer: `timer: already running` or `timer: started (created)`. Exits `1` if the timer is not active afterwards.

#### `restart`
`./build.sh restart [--interval V]` does the AWS steps, the interval change, the reload check and `reset-failed` as `start` does, then:

1. `systemctl restart` of the service. This runs a sync and waits for it to end. A run in progress is killed and started again; this is safe because a run can be repeated and the lock is released when the process ends.
2. `systemctl start` of the timer. The timer is never restarted, because that would reset its schedule.

Exits `1` when the run failed or the timer is not active afterwards.

#### `stop`
`./build.sh stop` stops the service first, then the timer. The timer is stopped even when stopping the service failed (exit `1` then), so the timer cannot bring the service back. Each prints `stopped` or `already stopped`. It never disables a unit.

#### `logs`
`./build.sh logs [--lines N] [--follow] [--files-only | --journal-only]` shows the log file of the latest day and the journal of the service:

- **File:** `catalog-sync_YYYY-MM-DD.log`, picked by the date in its name, in the repository `logs/` and in `/var/log/novarc/catalog`. Other names are ignored.
- **Journal:** `journalctl -u novarc-catalog-sync.service`.
- **Options:** `--lines N` (default `50`); `--follow` keeps both streams open until interrupted.
- Nothing to show prints `not installed` or `no catalog-sync_YYYY-MM-DD.log file`; the exit code is `0`.

#### `deploy`
`./build.sh deploy` prints `deploy: on hold`. EC2 deployment is not part of this script yet.

---

## 4. Robot Data in the Catalog

The views, the matching rules, the history tables and the log line per bucket are described in [DATABASE.md](DATABASE.md), section 4. The live test steps are in *Test the robot mapping* under Section 1.

---

## 5. Script Conventions & Security Model

- **One line per step:** Each step prints `already ...` when nothing needed doing, `created` (or `installed`, `applied`, `stopped`, `started`) when it changed something, and an error line when it failed. Every command can be run again.
- **Exit codes:**
  - `0`: success. Commands that find nothing to act on (for example `start` without the package) print `not installed` and exit `0`, except `run`, which exits `1`.
  - `1`: a step failed or something is not installed where the command needs it.
  - `2`: a wrong command or option.
- **No secrets on the command line:** The database URL is read from `/etc/novarc/catalog/catalog.env` and reaches child processes through their environment only. It is never printed.
- **Shell AWS settings are ignored:** `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, `AWS_PROFILE`, `AWS_DEFAULT_PROFILE`, `AWS_SECURITY_TOKEN`, `AWS_CONFIG_FILE` and `AWS_SHARED_CREDENTIALS_FILE` are unset for every `aws`, `cargo` and `sqlx` call.
- **`sudo` is called inside the script** where a step needs it (reading `/etc/novarc/catalog` before the `novarc` group applies to your session, `apt-get`, `systemctl`, running as `novarc`). Enter the `sudo` password when asked.
- **Declarative config files only:** Settings are in `build.conf` (this script) and `database.conf` (shared with `./setup-database.sh`). Nothing is read from environment variables.

---

## 6. Configuration Reference (`build.conf`)

| Group | Key(s) | Meaning |
|-------|--------|---------|
| **Repository & Run Paths** | `CATALOG_REPO` | Checkout of the `catalog-server` repository (`$HOME/dev/catalog-server`). |
| | `MIGRATIONS_DIR`, `SYNC_CONFIG`, `SYNC_BINARY` | Paths inside the repository. |
| | `RUN_BINARY`, `RUN_CONFIG`, `RUN_PATH` | Installed binary, installed config and `PATH` of `run`. |
| **Database & Audit** | `TEST_URL_VAR`, `API_TEST_URL_VAR` | Variables the PostgreSQL tests read their URL from (`CATALOG_SYNC_TEST_DATABASE_URL`; `CATALOG_API_TEST_DATABASE_URL` for the read-only role test). |
| | `ONLY_CRATE` | Crate whose test target `test --only` runs (`catalog-server`). |
| | `PROGRESS_POLL_SECONDS`, `PROGRESS_HEARTBEAT_SECONDS` | How often `test` looks for new cargo lines (`1`) and after how many silent seconds it prints a heartbeat (`20`). |
| | `AUDIT_ACCEPTED`, `AUDIT_DENY` | Accepted-advisory file (`audit-accepted.txt`) and the `cargo audit --deny` class (`warnings`). |
| **Packaging & Systemd** | `SERVICE_USER` | OS account of the packaged service (`novarc`). |
| | `DEB_PACKAGE`, `PACKAGE_NAME`, `DEB_DIR` | Cargo package, installed Debian package (`novarc-catalog-sync`) and the directory of the built `.deb`. |
| | `SERVER_DEB_PACKAGE`, `SERVER_PACKAGE_NAME`, `SERVER_BINARY`, `SERVER_RUN_BINARY` | The same for the server package (`novarc-catalog-server`), its built binary and its installed binary. |
| | `SERVER_DEB_FILE`, `SERVER_DEB_SCRIPTS` | One `mode\|path` row per file the server package holds, and the maintainer scripts it must hold. |
| | `SERVER_DENY_NAME`, `SERVER_DENY_TEXT` | File-name globs and text strings that must not appear in the server package. |
| | `UNIT`, `TIMER` | `novarc-catalog-sync.service` and `novarc-catalog-sync.timer`. |
| | `DROPIN_DIR`, `DROPIN_FILE`, `INTERVALS` | Development interval drop-in and the allowed values (`30s`, `1min`). |
| **AWS & Service Home** | `NOVARC_HOME`, `NOVARC_AWS_DIR`, `AWS_DIR_MODE`, `AWS_FILE_MODE`, `SSO_SESSION`, `OWNER_AWS_CONFIG` | The service user's AWS directory (`/var/opt/novarc/.aws`, directory `770`, files `660`), the SSO session name and the owner's AWS config the profiles are copied from. |
| | `ROBOT_DENY_PROFILE` | Profile `deny` puts on a robot bucket (`ota3-dev`). |
| | `AWS_UNSET` | Variables unset for `aws`, `cargo` and `sqlx` calls. |
| **Logging** | `LOCAL_LOG_DIR`, `LOG_FILE_PREFIX`, `SYSTEM_LOG_DIR` | Log directories (repository `logs/`, `/var/log/novarc/catalog`) and the file name prefix (`catalog-sync`). |
| | `LOG_LINES` | Default line count of `logs` (`50`). |

---

## 7. Troubleshooting (`Known Cases`)

| Output | Cause | Action |
|--------|-------|--------|
| `timer: disabled; the package enables it at install, reinstall the package to fix` | The package enables the timer at a fresh install only; this script never enables a unit. | Reinstall the package so its install step enables the timer. |
| `member, new login needed` | Group membership applies to new sessions. | Files in `/etc/novarc/catalog` are read through `sudo` until the next login. |
| `not installed: ...` | The package did not install the binary, the user `novarc` or the config. | The message names what is missing; build and install the package. |
| `$ENV_KEY is not set in /etc/novarc/catalog/catalog.env` | The database set-up has not written the env file. | Run `./setup-database.sh`. |
| `login failed` in the AWS steps | The device-code login was not confirmed or the profile is wrong. | Run `./build.sh aws` again and confirm the code in the browser. |
| `audit` row `FAIL` | An advisory is not in `audit-accepted.txt`, an entry is malformed or past its review date, or the advisory database could not be fetched. | Read the printed lines; accepting an advisory is the owner's decision. |
| `robot data '<key>': ... F>0` in `run` or `trigger` | The profile of that bucket is not logged in as `novarc`, is missing in `~/.aws/config`, or cannot read the bucket. The other buckets are not affected. | The line carries the error. `./build.sh aws` logs in; `aws-profiles-setup.sh` creates profiles. |
| No `robot data` line from `run` or `trigger` | The installed config has no `[robot_data.<key>]` table (the sync skips the robot pass silently), or the installed binary is older than the code. | `./build.sh config` adds the missing tables; `./build.sh build --deb` and `./build.sh install` install the current binary. |
| `relation "robot" does not exist` | Migration `0004` is not applied. | `./build.sh migrate`. |
| `exists and is not a synthetic robot: refused` from `./robot-seed.sh` | A robot with the configured bucket and id exists without the seed marker. | Nothing was written or deleted. Change `SEED_BUCKET` or `SEED_ROBOT_ID` in `robot-seed.conf`. |
| `service FAILED (result exit-code, exit N)` from `trigger` | The sync exited non-zero under systemd. | Read the journal lines printed above it, or run `./build.sh logs`. |

---

## 8. Script Tests

`tests/build.test.sh` runs `./build.sh` against fake `cargo`, `sqlx`, `aws`, `systemctl`, `journalctl` and `sudo` on a private `PATH`; it touches nothing real:

```bash
bash tests/build.test.sh
```

- **Expected:** the last line reads `passed N, failed 0`.

The tests of the database scripts (`./setup-database.sh`, `./catalog-report.sh`, `./robot-seed.sh`, `./purge-catalog.sh`) are listed in [DATABASE.md](DATABASE.md), section 7. They cannot show that the SQL runs on PostgreSQL; steps 10 and 12 of *Test the robot mapping* do.

---

## 9. Related Scripts

`./build.sh` does not call these; each has its own document, and `README.md` is the index.

| Script | Use it for | Document |
|--------|------------|----------|
| `./e2e.sh` | The whole sequence in one run: prerequisites, database, build, test, install, AWS, first sync, robot proof (`./robot-seed.sh all`), status, report. | [E2E-RUN.md](E2E-RUN.md) |
| `./setup-database.sh` | Role, databases and files; `init` calls it. | [DATABASE.md](DATABASE.md), section 2 |
| `./catalog-report.sh` | What the database holds; one robot or the robots of a bucket. | [DATABASE.md](DATABASE.md), section 4 |
| `./robot-seed.sh` | The bundle mapping proved on a synthetic robot. | [DATABASE.md](DATABASE.md), section 5 |
| `./purge-catalog.sh` | Back to "nothing installed" (see *Start again from zero*). | [DATABASE.md](DATABASE.md), section 8 |
| `./install-prerequisites.sh` | The toolchain and tools; `init` calls it. | [INSTALL-PREREQUISITES.md](INSTALL-PREREQUISITES.md) |

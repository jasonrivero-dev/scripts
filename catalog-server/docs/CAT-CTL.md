# `cat-ctl.sh`: Build, Install, Control, Test and Uninstall the Catalog Locally

`./cat-ctl.sh` is the local control CLI for the catalog (sync and REST server) built from the `catalog-server` repository. It wraps setup, database migrations, AWS SSO login for the service user, Rust builds and `.deb` packaging, quality checks, `systemd` service/timer management, one-off data ingestion, log inspection, and installed sync-config edits.

Run commands from `~/dev/scripts/catalog-server`:

```bash
./cat-ctl.sh --help
```

---

## 1. Command Map (By Lifecycle Stage)

| Stage | Command | Summary |
|-------|---------|---------|
| **Setup** | `init` | Bootstrap prerequisites, access checks, migrations and AWS login (the database comes from `./local-install.sh`). |
| | `access` | Verify `novarc` group membership and permissions/ACLs on `/etc/novarc/catalog`. |
| | `migrate` | Apply pending `sqlx` migrations using the URL from `catalog.env`. |
| | `aws` | Sync config, create `/var/opt/novarc/.aws`, and run device-code SSO login as `novarc`. |
| | `logout` | Log `novarc` out of AWS (clears cached SSO tokens/credentials for all profiles). |
| **Data & Service** | `ingest [--force] [--source KEY]` | Run a one-off sync as `novarc` without `systemd`. |
| | `trigger` | Run `novarc-catalog-sync.service` once via `systemd` and print its invocation journal. |
| | `start [--interval V]` | Start `novarc-catalog-sync.timer` (optional `30s`, `1min`, or `default` drop-in). |
| | `stop` | Stop the service, then stop the timer. |
| | `restart [--interval V]` | Reset failed state, restart the service (blocking), and ensure the timer is active. |
| **Server** | `start`, `stop`, `restart`, `status` + `server`, `https` or `all` | Control the REST server, its HTTPS front, or both and the sync timer, through the packaged `catalog-ctl`. |
| | `logs server\|https\|all [--lines N] [--follow]` | Journal of the server, of its HTTPS front, or of both and the sync. |
| **Inspect** | `status` | Report binary, database/migration state, service/timer state, and AWS login status. |
| | `logs [options]` | Show or follow the latest daily log file and `systemd` journal. |
| **Build & Quality** | `build [--deb]` | Build workspace release binary; `--deb` also builds the `.deb` packages, the web test app's package for the host included (needs Dart and Flutter; output in `local/deb`), and checks their contents. |
| | `install` | Install or reinstall the newest `.deb` packages from `target/debian`. |
| | `purge [--database]` | Uninstall both packages and keep the data; `--database` removes the data too. |
| | `format` | Run `cargo fmt` over the workspace. |
| | `test [options]` | Run `fmt`, `lint`, `unit`, `integration`, and `audit` stages with a PASS/FAIL summary table. |
| **Sync Config** | `config` | Append missing `[robot_data.<key>]` tables and add `aws_profile` lines to `/etc/novarc/catalog/catalog-sync.toml`. |
| | `prune` | Remove stale `[robot_data.<key>]` tables no longer present in the repository config. |
| | `deny KEY [--profile P]` | Fault-test helper: set `aws_profile` on `[robot_data.KEY]` to `P` (default `ROBOT_DENY_PROFILE`). |
| | `allow` | Restore `[robot_data.<key>]` profiles in the installed config to the repository values. |
| **Other** | `deploy [--env NAME]` | Runs `build --deb`, then `catalog-host.sh install` for the host of `NAME` (default env of `catalog-host.sh`); returns the install's exit code. |

---

## 2. Core Workflows

### First-Time Laptop Bootstrap

1. Install the prerequisites, build and install both packages, create the signing key pair:

   ```bash
   ./install-prerequisites.sh
   ./cat-ctl.sh build --deb
   ./cat-ctl.sh install
   ./api-keys.sh
   ```

   - Expected: each step ends in `already ...` or `created`; the package paths are printed.

2. Log in to AWS as the service user, then install the catalog with the packaged installer (database, roles, secrets, env files) and create the test database:

   ```bash
   ./cat-ctl.sh aws
   ./cat-ctl.sh config
   ./local-install.sh
   ./local-test-db.sh
   ```

   - Expected: the device-code login in your browser; the installer ends with `already: https check: https://localhost answers 401 without a token` and exit `0`; `database catalog_test: created`. Details: [DATABASE.md](DATABASE.md), section 2.

3. Check access, apply the migrations, run the quality suite and check the state:

   ```bash
   ./cat-ctl.sh init
   ./cat-ctl.sh test
   ./cat-ctl.sh status
   ```

   - Expected: `init: done`; every stage row `PASS`; `status` shows binary, database, service, timer, and profile login state.

*(For automated end-to-end execution with a phase table, see [E2E-RUN.md](E2E-RUN.md).)*

### Edit, Build, and Test Loop

```bash
./cat-ctl.sh format
./cat-ctl.sh test --stage fmt --stage lint --stage unit
```

- Run a single target integration test with full output:

  ```bash
  ./cat-ctl.sh test --stage integration --only <target> [--nocapture]
  ```

- Run the dependency audit:

  ```bash
  ./cat-ctl.sh test --stage audit
  ```

  Accepting an advisory is an owner decision: add `RUSTSEC-YYYY-NNNN | reason | review-by YYYY-MM-DD` to `audit-accepted.txt` in the `catalog-server` repository. Expired review dates fail the stage.

### Ad-Hoc Ingestion vs. `systemd`

- Direct run (bypasses `systemd` sandbox):

  ```bash
  ./cat-ctl.sh build
  ./cat-ctl.sh ingest --source unstable-packages
  ```

- Packaged `systemd` lifecycle:

  ```bash
  ./cat-ctl.sh build --deb
  ./cat-ctl.sh install
  ./cat-ctl.sh trigger
  ./cat-ctl.sh start --interval 30s
  ./cat-ctl.sh restart
  ./cat-ctl.sh start --interval default
  ./cat-ctl.sh stop
  ```

### Reset and Rebuild From Zero

To remove the software use `./cat-ctl.sh purge`; with the data, `./cat-ctl.sh purge --database`. The steps below remove the data and the tools `install-prerequisites.sh` installed, and keep the packages; `./cat-ctl.sh` never calls `./purge-catalog.sh`. Full database/purge details are in [DATABASE.md](DATABASE.md), section 8.

```bash
./cat-ctl.sh stop all
./purge-catalog.sh --check
./purge-catalog.sh
./purge-catalog.sh --check
./local-install.sh
./local-test-db.sh
./cat-ctl.sh init
```

- Kept on purpose: installed `.deb` packages, `/etc/novarc/catalog/catalog-sync.toml`, `novarc` group, `/etc/novarc/catalog`, AWS profile configs/logins (use `./cat-ctl.sh logout` to clear SSO sessions), PostgreSQL cluster, and repository checkouts.

### Robot Mapping Verification Procedure

**Prerequisites:** package installed, `./cat-ctl.sh init` completed, and `~/.aws/config` contains `swr-test`, `novai-test`, `novai-prod`, and `cat-prod`. See [DATABASE.md](DATABASE.md), sections 4–5 for view definitions and synthetic robot details.

| # | Command | Expected | Proves |
|---|---------|----------|--------|
| 1 | `./cat-ctl.sh test` | All rows `PASS`; integration includes `postgres_robot_formats` and `postgres_robot_views` | C20, mapping tests |
| 2 | `./cat-ctl.sh build --deb` | Both `.deb` paths printed; server `package content:` checks pass | Current build & packaging |
| 3 | `./cat-ctl.sh install` | `installed` or `already installed` for both packages | Installed binary includes robot pass |
| 4 | `./cat-ctl.sh migrate` | `migrations: applied (created)` or `already applied` | Schema, views, trigger |
| 5 | `./cat-ctl.sh aws` | Missing `robot_data` and `release_notes` tables & `aws_profile` lines synced; profiles logged in as `novarc` | C22 |
| 6 | `./cat-ctl.sh ingest` | One `robot data '<key>': ...` line per bucket with `F` = `0`; exit `0` | C1, C2, C6, C7, C7a, C21 |
| 7 | `./cat-ctl.sh ingest` | `S=0`, `R=0` per bucket; `U` matches prior `S` | C3 |
| 8 | `./catalog-report.sh` | Section 8: `robots` = `snapshots` = prior `S`, `changes` = `0` | C4, C5 baseline |
| 9 | `./catalog-report.sh --robot novai-test` | Robot list with `snapshot_at`, `entries`, `bundles`, `novarc_other` | C2 |
| 10 | `./robot-seed.sh all` | `created`, 8 `verify: PASS` lines, `removed`, exit `0` | C11–C14, C16, C19 |
| 11 | `./catalog-report.sh` | Section 8 has no `synthetic-e2e` row | Cleanup |
| 12 | `./catalog-report.sh --robot novai-test:ID` / `swr-test:ID` | Bundles `(0 rows)`; `luna` -> `novarc-luna`; Windows entries `is_novarc` `f` | C10, C14, C15, C17 |
| 13 | `./cat-ctl.sh ingest` (after report change) + `--robot BUCKET:ID` | Change rows (`added`, `removed`, `version_changed`) | C5 |
| 14 | `./cat-ctl.sh deny swr-test`, `./cat-ctl.sh ingest`, then `./cat-ctl.sh allow`, `./cat-ctl.sh ingest` | Denied run: `not read: ` with the bucket's name near the end, `not read=1` in the last line, every other bucket processed, exit `0`; restored run: `not read=0`, exit `0` | C9 |
| 15 | Repeat 6 & 12 on a robot with `novarc-bundle-*` (post-PR 19) | `in_catalog` and `installed` match pinned versions | C11 on real data |

---

## 3. Command Reference

### Setup & Auth
- **`init`**: Runs `install-prerequisites.sh`, `access`, `migrate` and the service-user AWS setup. Stops on first failure. The database comes from `./local-install.sh`, which runs first.
- **`access`**: Verifies `novarc` group (required), reports `novarc` user status, adds caller to `novarc` group if needed, and checks modes/ACLs on `/etc/novarc/catalog`, `DB.secrets`, and `catalog.env` without mutating file modes.
- **`migrate`**: Runs `sqlx migrate run` with `DATABASE_URL` derived from `catalog.env`.
- **`aws`**: Syncs profiles into the installed config, creates `/var/opt/novarc/.aws` (`novarc:novarc`, dir `770`, config `660`) from `~/.aws/config`, and runs device-code SSO login for unauthenticated profiles.
- **`logout`**: Runs `aws sso logout` as `novarc` (clears all profiles sharing the SSO session).

### Server and uninstall
- **`start|stop|restart|status|logs server|https|all`**: Runs `CTL` of `catalog-host.conf` with sudo and returns its exit code; prints `started`, `stopped`, `restarted` or `already` per unit. `server` and `all` also work on the host through `./catalog-host.sh`; `https` is for the laptop only. Without a target, or with `sync`, these commands are the sync commands below. `https` is the HTTPS front `https://localhost`, which `./local-install.sh` sets up on the laptop only; `all` includes it when it is set up. `status https` returns `0` when the front runs, even if the server behind it does not answer, so read its second line. When the package is not installed it says whether anything still answers at `https://localhost` and returns `1`.
- **`purge [--database]`**: Removes the server package, then the sync package. The HTTPS front, its certificate and the trust in it go with the server package; Caddy stays installed. If a browser keeps the certificate, `purge` stops and says to close the browser. The packages take `catalog-sync.toml` and the log files with them; the database, the secret files, the signing key pair and the AWS logins stay, so run `config` and `./local-install.sh` after the next `install`. `--database` first drops `catalog_test` (`./local-test-db.sh --drop`), then runs the packaged installer with `--drop-data --yes`; a failure there keeps the packages. A second run prints `already removed`. `install` and `purge` wait up to `DPKG_LOCK_WAIT_SECONDS` while another package program (Ubuntu's updater, for example) is busy.

### Data & Service (`systemd`)
- **`ingest [--force] [--source KEY]`**: Executes `RUN_BINARY --config RUN_CONFIG` as `novarc` with a sanitized environment (`HOME=/var/opt/novarc`, `RUN_PATH`, and `catalog.env` variables). Passing `--source` skips the robot data pass.
- **`trigger`**: Checks daemon reload, clears failed state, runs `novarc-catalog-sync.service` once via `systemctl start`, prints only that invocation's journal (`_SYSTEMD_INVOCATION_ID`), and exits `1` on failure.
- **`start [--interval V]`**: Logs in as `novarc`, optionally writes/removes `/run/systemd/system/novarc-catalog-sync.timer.d` (`30s`, `1min`, or `default`), reloads if needed, warns if timer is disabled (never enables units), clears failed state, and starts the timer.
- **`stop`**: Stops the service first, then attempts to stop the timer even if stopping the service fails.
- **`restart [--interval V]`**: Same preflight as `start`, then restarts the service (blocking) and starts the timer without resetting its schedule.

### Inspect
- **`status`**: Non-destructive check of binary, DB connectivity/migrations, service state, timer state/interval, and per-profile AWS login.
- **`logs [--lines N] [--follow] [--files-only | --journal-only]`**: Shows the latest `catalog-sync_YYYY-MM-DD.log` in configured log directories and `journalctl -u novarc-catalog-sync.service`.

### Build & Quality
- **`build [--deb]`**: Runs `cargo build --workspace --release`; with `--deb`, builds both `.deb` packages and runs server package content/script/denylist checks.
- **`install`**: Installs the newest `.deb` per package from `target/debian` via `sudo apt-get install` (`--reinstall` if the binary hash differs).
- **`format`**: Runs `cargo fmt --all` if `--check` fails.
- **`test [--stage S] [--only T [--nocapture]]`**: Runs requested stages (`fmt`, `lint`, `unit`, `integration`, `audit`), monitors progress with heartbeats, passes `CATALOG_SYNC_TEST_DATABASE_URL` and `CATALOG_API_TEST_DATABASE_URL` via environment only, and prints a summary table.

### Installed Sync Config
- **`config`**: Backs up `catalog-sync.toml` (`root:novarc` `0640`), appends missing `[robot_data.<key>]` tables, and adds missing `aws_profile` lines without overwriting differing existing profiles.
- **`prune`**: Backs up `catalog-sync.toml` and removes `[robot_data.<key>]` tables absent from the repository config.
- **`deny KEY [--profile P]`**: Backs up `catalog-sync.toml` and sets `[robot_data.KEY]`'s `aws_profile` to `P` (default `ROBOT_DENY_PROFILE`). Refuses the bucket's own profile.
- **`allow`**: Backs up `catalog-sync.toml` and restores all `[robot_data.<key>]` profiles to the repository config.

### Other
- **`deploy [--env NAME]`**: Runs `build --deb` (both packages and the server package content check), then `HOST_SCRIPT install [--env NAME]`. A failed build stops it before any contact with the host. Exit code is the build's or the install's (11: AWS credentials missing on the host).

---

## 4. Conventions, Security & Configuration

- **Idempotency & exit codes**: `0` on success (or not-installed no-op except `ingest`), `1` on runtime/step failure, `2` on invalid CLI arguments.
- **Secrets & AWS env isolation**: `DATABASE_URL` is never printed. Shell AWS credentials/profile variables listed in `AWS_UNSET` are unset for `aws`, `cargo`, and `sqlx`.
- **Configuration**: Declarative settings live in `cat-ctl.conf` (renamed from `build.conf`), `database.conf`, and `api.conf`. Modular libraries live under `scripts/catalog-server/lib/`.

### Configuration Reference (`cat-ctl.conf`)

| Group | Key(s) | Meaning |
|-------|--------|---------|
| **Repository & Run Paths** | `CATALOG_REPO` | Checkout of the `catalog-server` repository (`$HOME/dev/catalog-server`). |
| | `MIGRATIONS_DIR`, `SYNC_CONFIG`, `SYNC_BINARY` | Paths inside the repository. |
| | `RUN_BINARY`, `RUN_CONFIG`, `RUN_PATH` | Installed binary, installed config, and `PATH` for `ingest`. |
| **Database & Audit** | `TEST_URL_VAR`, `API_TEST_URL_VAR` | Environment variable names for PostgreSQL and read-only API test URLs. |
| | `ONLY_CRATE` | Crate whose target `test --only` runs (`catalog-server`). |
| | `PROGRESS_POLL_SECONDS`, `PROGRESS_HEARTBEAT_SECONDS` | Test output polling interval and silent heartbeat threshold. |
| | `AUDIT_ACCEPTED`, `AUDIT_DENY` | Accepted advisory list (`audit-accepted.txt`) and `cargo audit --deny` level (`warnings`). |
| **Packaging & Systemd** | `SERVICE_USER` | OS account of the packaged service (`novarc`). |
| | `DEB_PACKAGE`, `PACKAGE_NAME`, `DEB_DIR` | Sync package names and `.deb` output directory. |
| | `SERVER_DEB_PACKAGE`, `SERVER_PACKAGE_NAME`, `SERVER_BINARY`, `SERVER_RUN_BINARY` | Server package names and binary paths. |
| | `SERVER_DEB_FILE`, `SERVER_DEB_SCRIPTS` | Expected `mode\|path` entries and maintainer scripts in the server `.deb`. |
| | `SERVER_DENY_NAME`, `SERVER_DENY_TEXT`, `SERVER_DENY_TEXT_EXEMPT` | Denied file-name globs and text patterns in the server `.deb`; `<path glob>\|<text>` rows exempt the host installer files from one text. |
| | `HOST_SCRIPT` | Script `deploy` runs after `build --deb` to install on a host (`catalog-host.sh`). |
| | `UNIT`, `TIMER` | `novarc-catalog-sync.service` and `novarc-catalog-sync.timer`. |
| | `DROPIN_DIR`, `DROPIN_FILE`, `INTERVALS` | Drop-in override path and allowed intervals (`30s`, `1min`). |
| **AWS & Service Home** | `NOVARC_HOME`, `NOVARC_AWS_DIR`, `AWS_DIR_MODE`, `AWS_FILE_MODE`, `SSO_SESSION`, `OWNER_AWS_CONFIG` | Service-user AWS directory, modes, SSO session, and source config. |
| | `ROBOT_DENY_PROFILE` | Default profile used by `deny` (`ota3-dev`). |
| | `AWS_UNSET` | Environment variables unset for `aws`, `cargo`, and `sqlx`. |
| **Logging** | `LOCAL_LOG_DIR`, `LOG_FILE_PREFIX`, `SYSTEM_LOG_DIR` | Log directories and daily log prefix (`catalog-sync`). |
| | `LOG_LINES` | Default line count for `logs` (`50`). |

---

## 5. Troubleshooting

| Symptom | Cause | Action |
|---------|-------|--------|
| `timer: disabled; ...` | Package enables timer on fresh install only | Reinstall package with `./cat-ctl.sh install` |
| `member, new login needed` | Group membership not active in current shell | Use `sudo` for now; re-login to refresh session |
| `not installed: ...` | Binary, user, or config missing | Run `./cat-ctl.sh build --deb` and `./cat-ctl.sh install` |
| `login failed` in AWS steps | Device code unconfirmed or profile missing | Confirm code in browser; verify `~/.aws/config` |
| `audit` row `FAIL` | Unaccepted, malformed, or expired advisory | Review with owner and update `audit-accepted.txt` |
| `robot data '<key>': ... F>0` | Bucket profile unauthenticated or unauthorized | Run `./cat-ctl.sh aws` and check IAM/SSO profile |
| No `robot data` line in `ingest` | Missing `[robot_data.<key>]` tables or stale binary | Run `./cat-ctl.sh config`, rebuild/install, re-run |
| `relation "robot" does not exist` | Pending migrations | Run `./cat-ctl.sh migrate` |
| `service FAILED (result ...)` | Sync exited non-zero under `systemd` | Inspect `./cat-ctl.sh logs` or `trigger` output |

---

## 6. Tests & Related Docs

- Script test suite: `bash tests/cat-ctl.test.sh` (fake tooling on private `PATH`).
- Related docs: [E2E-RUN.md](E2E-RUN.md), [DATABASE.md](DATABASE.md), [API.md](API.md), [INSTALL-PREREQUISITES.md](INSTALL-PREREQUISITES.md), [TEST-LAPTOP-MOCK-ROBOTS.md](../guides/TEST-LAPTOP-MOCK-ROBOTS.md), [TEST-EC2-CATALOG.md](../guides/TEST-EC2-CATALOG.md).
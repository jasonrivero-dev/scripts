# build.sh: build, test, run and control catalog-sync on the laptop

`build.sh` wraps every step of working with the catalog-sync service from the `catalog-server` repository: set-up, migrations, AWS login of the service user, build, test, packaging, install, systemd control, one-off runs and logs. Run it from `~/dev/scripts/catalog-server`.

```bash
./build.sh --help
```

## Conventions

- **One line per step.** Each step prints `already ...` when nothing needed doing, `created` (or `installed`, `applied`, `stopped`, `started`) when it changed something, and an error line when it failed. Every command can be run again.
- **Exit codes.** `0` success, `1` a step failed or something is not installed where the command needs it, `2` a wrong command or option. Commands that find nothing to act on (for example `start` without the package) print `not installed` and exit `0`, except `run`, which exits `1`.
- **No secrets on the command line.** The database URL is read from `/etc/novarc/catalog/catalog.env` and reaches child processes through their environment only. It is never printed.
- **Shell AWS settings are ignored.** `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, `AWS_PROFILE`, `AWS_DEFAULT_PROFILE`, `AWS_SECURITY_TOKEN`, `AWS_CONFIG_FILE` and `AWS_SHARED_CREDENTIALS_FILE` are unset for every `aws`, `cargo` and `sqlx` call.
- **sudo is called inside the script** where a step needs it (reading `/etc/novarc/catalog` before the `novarc` group applies to your session, `apt-get`, `systemctl`, running as `novarc`). Enter the sudo password when asked.
- **Settings** are in `build.conf` (this script) and `database.conf` (shared with `setup-database.sh`). Nothing is read from environment variables.

## Settings in build.conf

| Key | Meaning |
|-----|---------|
| `CATALOG_REPO` | Checkout of the catalog-server repository (`$HOME/dev/catalog-server`). |
| `TEST_URL_VAR` | Variable the PostgreSQL tests read their URL from (`CATALOG_SYNC_TEST_DATABASE_URL`). |
| `SERVICE_USER` | OS account of the packaged service (`novarc`). |
| `MIGRATIONS_DIR`, `SYNC_CONFIG`, `SYNC_BINARY` | Paths inside the repository. |
| `AUDIT_ACCEPTED`, `AUDIT_DENY` | Accepted-advisory file (`audit-accepted.txt`) and the `cargo audit --deny` class (`warnings`). |
| `DEB_PACKAGE`, `PACKAGE_NAME`, `DEB_DIR` | Cargo package, installed Debian package (`novarc-catalog-sync`) and the directory of the built `.deb`. |
| `LOCAL_LOG_DIR`, `LOG_FILE_PREFIX`, `SYSTEM_LOG_DIR` | Log directories (repository `logs/`, `/var/log/novarc/catalog`) and the file name prefix (`catalog-sync`). |
| `UNIT`, `TIMER` | `novarc-catalog-sync.service` and `novarc-catalog-sync.timer`. |
| `NOVARC_HOME`, `NOVARC_AWS_DIR`, `AWS_DIR_MODE`, `AWS_FILE_MODE`, `SSO_SESSION`, `OWNER_AWS_CONFIG` | The service user's AWS directory (`/var/opt/novarc/.aws`, directory 770, files 660), the SSO session name and the owner's AWS config the profiles are copied from. |
| `RUN_BINARY`, `RUN_CONFIG`, `RUN_PATH` | Installed binary, installed config and `PATH` of `run`. |
| `DROPIN_DIR`, `DROPIN_FILE`, `INTERVALS` | Development interval drop-in and the allowed values (`30s`, `1min`). |
| `LOG_LINES` | Default line count of `logs` (50). |
| `AWS_UNSET` | Variables unset for `aws`, `cargo` and `sqlx` calls. |

## Command reference

### init

`./build.sh init` runs, in order: `install-prerequisites.sh`, `setup-database.sh`, `access`, `migrate`, then the AWS steps (`config`, `aws`). It stops at the first failure. Ends with `init: done`. Takes no options.

### access

`./build.sh access` checks the `novarc` group and the owner's access to the novarc files.

- User `novarc`: `already exists`, or `not yet (the package creates it)`.
- Group `novarc`: must exist (`setup-database.sh` creates it); exit 1 if missing.
- The owner is added to the group when missing (`created`). A `new login needed` warning means the group applies to new sessions only; files are read through sudo until then.
- For `/etc/novarc/catalog`, `DB.secrets` and `catalog.env`: owner, group, mode and extended ACLs. Reports a wrong mode or an ACL mask that removes group read. It never changes them.

### migrate

`./build.sh migrate` applies the pending database migrations with `sqlx migrate run` using the URL of `catalog.env`. Prints `migrations: already applied` or `migrations: applied (created)`; verifies that none stay pending.

### aws

`./build.sh aws` prepares and logs in the service user:

1. Adds the `aws_profile` lines to the installed sync config (the `config` step).
2. Creates `/var/opt/novarc/.aws` (owner `novarc:novarc`, mode 770, config 660) with the SSO session and the profiles copied from your own `~/.aws/config`. Nothing else in `/var/opt/novarc` is touched; a home directory that `novarc` or the group cannot traverse is reported, not fixed.
3. Runs the device-code login as `novarc` once per profile in the sync config that is not logged in: open the printed URL in a browser and confirm the code.

A profile that is already logged in prints `already logged in as novarc` and no login is started.

### config

`./build.sh config` adds the `aws_profile` lines of the repository's `config/catalog-sync.toml` to the installed `/etc/novarc/catalog/catalog-sync.toml`: `ota3-dev` on `unstable-packages` and `artifacts.dev`, `ota3-prod` on `staging-packages`, `prod-packages` and `artifacts.prod`. Each `[robot_data.<key>]` table gets `aws_profile = "<key>"` as its profile name, matched by the id `robot_data:<key>`.

- A backup `catalog-sync.toml.bak-<UTC time>` is written first; the file stays `root:novarc` mode 0640.
- No other line changes. A source that already has a different `aws_profile` keeps it and is reported as `left as it is`.
- `already has the aws_profile lines` when nothing is missing.
- Installed file not present yet: `deferred`, exit 0. Repository config missing, or the installed file without a source, artifacts or robot_data table: exit 1.
- Laptop only. On EC2 the file keeps no `aws_profile` lines (instance role).

`init`, `aws`, `start`, `restart`, `trigger` and `run` run this step by themselves before their AWS steps.

### build

`./build.sh build [--deb]` runs `cargo build --workspace --release`. Prints `binary: built` or `binary: already up to date`. With `--deb` it then runs `cargo deb` and prints the path of the package. Any other option exits 2.

### format

`./build.sh format` runs `cargo fmt` over the workspace. Prints `format: already formatted` when nothing changes, `format: formatted` when it rewrote files. Takes no options.

### test

`./build.sh test [--stage S]...` runs the stages in this order and prints one PASS/FAIL table (`RESULT STAGE PASSED FAILED IGNORED NOTE`). Exit 1 when any row failed; the other stages still run. Without `--stage` all stages run. `--stage` can be given several times.

| Stage | Runs |
|-------|------|
| `fmt` | `cargo fmt --all -- --check` |
| `lint` | `cargo clippy --workspace --all-targets -- -D warnings` |
| `unit` | `cargo test --workspace --lib --bins` |
| `integration` | `cargo test --workspace --test '*'`; the PostgreSQL tests use the database `catalog_test` (URL from `catalog.env` with the database name swapped in). Without a test database name the PostgreSQL tests are skipped and the note says so. |
| `audit` | `cargo audit --deny warnings` with every accepted advisory passed as `--ignore` |

The counts of the unit and integration rows are summed from the `test result` lines. A failing stage prints its failing test names or error lines.

**Accepted advisories.** The file `audit-accepted.txt` in the catalog-server repository lists them, one per line: `RUSTSEC-YYYY-NNNN | reason | review-by YYYY-MM-DD`; blank lines and lines starting with `#` are ignored. A missing file means none are accepted. Each accepted advisory is printed in the audit output and counted in the table note. A malformed entry, or one whose review date has passed, fails the stage and `cargo audit` is not run. There is no other way to suppress an advisory. `cargo audit` fetches the RustSec database, so it needs network access.

### install

`./build.sh install` installs the newest `.deb` in `target/debian` with `sudo apt-get install`.

- `package: already installed` when the package version and the binary both match the built ones.
- Same version but a different binary: reinstalled (`--reinstall`).
- No `.deb`: exit 1 with the hint to run `build --deb`.

### status

`./build.sh status` prints, one line each:

- Binary built or not.
- Database reachable and migrations applied or pending.
- Service state and last result; a failed last run is shown as `last run FAILED`.
- Timer: enabled state (a disabled timer is warned about), active state, next and last run, and the interval with its source: `packaged default` or `development override active`.
- AWS login of `novarc` per profile.

Missing pieces are reported as `not installed` or `not logged in`; the exit code is 0.

### start

`./build.sh start [--interval V]` starts the timer; `V` is `30s`, `1min` or `default`.

1. Runs the AWS steps (login as `novarc`).
2. With `--interval`, writes or removes the drop-in under `/run/systemd/system/novarc-catalog-sync.timer.d`: the text goes to a temp file, is installed as `root:root` 0644 and renamed into place, then `daemon-reload`. `default` deletes the drop-in. A reboot clears it. `already 30s` or `already the packaged default` when nothing changes.
3. Runs `daemon-reload` when systemd reports changed unit files.
4. Warns when the timer is not enabled. The package enables it at install; this script never enables or disables a unit.
5. Clears a failed service state (`reset-failed`), then starts the timer: `timer: already running` or `timer: started (created)`. Exit 1 if the timer is not active afterwards.

### stop

`./build.sh stop` stops the service first, then the timer. The timer is stopped even when stopping the service failed (exit 1 then), so the timer cannot bring the service back. Each prints `stopped` or `already stopped`. It never disables a unit.

### restart

`./build.sh restart [--interval V]` does the AWS steps, the interval change, the reload check and `reset-failed` as `start` does, then:

1. `systemctl restart` of the service. This runs a sync and waits for it to end. A run in progress is killed and started again; this is safe because a run can be repeated and the lock is released when the process ends.
2. `systemctl start` of the timer. The timer is never restarted, because that would reset its schedule.

Exit 1 when the run failed or the timer is not active afterwards.

### trigger

`./build.sh trigger` runs the service once through systemd: AWS steps, reload check, `reset-failed`, then `systemctl start novarc-catalog-sync.service`, which waits for the one-shot to end (and joins a run already in progress).

It then prints the journal lines of that run only (`journalctl _SYSTEMD_INVOCATION_ID=<id>`) and one result line: `service result success (exit 0)`, or `service FAILED (result R, exit N)` with exit 1. The timer is not touched. This checks the unit file, the service user and the sandbox settings, which `run` does not, because `run` starts the binary directly.

### run

`./build.sh run [--force] [--source KEY]` runs a one-off sync as `novarc` without systemd: `/opt/novarc/catalog/catalog-sync --config /etc/novarc/catalog/catalog-sync.toml`. The environment is empty except `HOME=/var/opt/novarc`, `PATH` from `RUN_PATH` and the variables of `catalog.env`.

- Only `--force` and `--source KEY` are passed to the binary; `KEY` may contain letters, digits, `.`, `_` and `-`. Anything else exits 2.
- Runs the AWS steps first.
- `not installed` (exit 1) when the binary, the user `novarc` or the installed config is missing, or when `catalog.env` has no database URL.
- Prints `run: finished (exit 0)` or `run: failed (exit N)`; the exit code is the binary's.

### logs

`./build.sh logs [--lines N] [--follow] [--files-only | --journal-only]` shows the log file of the latest day and the journal of the service.

- File: `catalog-sync_YYYY-MM-DD.log`, picked by the date in its name, in the repository `logs/` and in `/var/log/novarc/catalog`. Other names are ignored.
- Journal: `journalctl -u novarc-catalog-sync.service`.
- `--lines N` (default 50), `--follow` keeps both streams open until interrupted.
- Nothing to show prints `not installed` or `no catalog-sync_YYYY-MM-DD.log file`; the exit code is 0.

### deploy

`./build.sh deploy` prints `deploy: on hold`. EC2 deployment is not part of this script yet.

## Scenarios

Each scenario starts from the state named in its heading.

### First time on a laptop (nothing installed)

1. Run everything that needs no package.

   ```bash
   ./build.sh init
   ```

   - Expected: the installer, database, access, migration and AWS steps each end in `already ...` or `created`, then `init: done`. The device-code login asks for a browser confirmation.

2. Build and test.

   ```bash
   ./build.sh build --deb
   ```

   ```bash
   ./build.sh test
   ```

   - Expected: the package path, then a table where every row is `PASS`.

3. Install and check.

   ```bash
   ./build.sh install
   ```

   ```bash
   ./build.sh status
   ```

   - Expected: `package: installed novarc-catalog-sync <version> (created)`; status shows the binary, database, service, timer and both AWS profiles.

The same sequence with a phase table is automated by `e2e.sh`; see `docs/E2E-RUN.md`.

### Edit, build and test loop

```bash
./build.sh format
```

```bash
./build.sh test
```

- Expected: `format: already formatted` (or `formatted`), then the table. Run one stage with `./build.sh test --stage unit`, several with `./build.sh test --stage lint --stage audit`.
- If a row is `FAIL`, its failing lines are printed above the table. Fix the cause and run the same command again.

### Try a change without the service

```bash
./build.sh build
```

```bash
./build.sh run --source unstable-packages
```

- Expected: `run: finished (exit 0)`.

### Try the packaged service under systemd

```bash
./build.sh build --deb
```

```bash
./build.sh install
```

```bash
./build.sh trigger
```

- Expected: `package: installed ...` or `already installed`, then the journal lines of one run and `service result success (exit 0)`.
- A failure prints `service FAILED (result R, exit N)` and exits 1; read the journal lines above it.

Then run on a timer:

```bash
./build.sh start --interval 30s
```

```bash
./build.sh status
```

- Expected: `timer: started (created)` (or `already running`), and `timer: interval 30s (development override active ...)`.

After a change to the package or the unit files:

```bash
./build.sh restart
```

- Expected: `daemon-reload (created)` when the unit files changed, `service: restarted`, `timer: active`.

Back to the packaged interval and stop:

```bash
./build.sh start --interval default
```

```bash
./build.sh stop
```

- Expected: `interval: back to the packaged default (created)`; `service: ... stopped` or `already stopped`, then `timer: stopped`.

### Dependency audit with an accepted advisory

1. Run the audit.

   ```bash
   ./build.sh test --stage audit
   ```

   - Expected: a `PASS` row. A `FAIL` row prints the advisory ID, crate and title.

2. Accepting an advisory is the owner's decision. Add a line to `audit-accepted.txt` in the catalog-server repository: `RUSTSEC-YYYY-NNNN | reason | review-by YYYY-MM-DD`, then run step 1 again.

   - Expected: `accepted advisory: RUSTSEC-YYYY-NNNN` in the output and `accepted advisories: 1` in the note.
   - The stage fails again once the review date has passed.

## Known cases

| Output | Cause | Action |
|--------|-------|--------|
| `timer: disabled; the package enables it at install, reinstall the package to fix` | The package enables the timer at a fresh install only; this script never enables a unit. | Reinstall the package so its install step enables the timer. |
| `member, new login needed` | Group membership applies to new sessions. | Files in `/etc/novarc/catalog` are read through sudo until the next login. |
| `not installed: ...` | The package did not install the binary, the user `novarc` or the config. | The message names what is missing; build and install the package. |
| `$ENV_KEY is not set in /etc/novarc/catalog/catalog.env` | The database set-up has not written the env file. | Run `./setup-database.sh`. |
| `login failed` in the AWS steps | The device-code login was not confirmed or the profile is wrong. | Run `./build.sh aws` again and confirm the code in the browser. |
| `audit` row FAIL | An advisory is not in `audit-accepted.txt`, an entry is malformed or past its review date, or the advisory database could not be fetched. | Read the printed lines; accepting an advisory is the owner's decision. |
| `service FAILED (result exit-code, exit N)` from `trigger` | The sync exited non-zero under systemd. | Read the journal lines printed above it, or run `./build.sh logs`. |

## Tests

`tests/build.test.sh` runs `build.sh` against fake `cargo`, `sqlx`, `aws`, `systemctl`, `journalctl` and `sudo` on a private `PATH`; it touches nothing real.

```bash
bash tests/build.test.sh
```

- Expected: the last line reads `passed N, failed 0`.

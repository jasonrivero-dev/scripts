# catalog-server: scripts

Scripts for the catalog server that live outside its own repository.

## install-prerequisites.sh

Installs and verifies the tools listed in `prerequisites.conf` (the list mirrors `docs/PREREQUISITES.md` of the
catalog-server repository). To change the list, edit `prerequisites.conf`; no code changes.

```bash
cd ~/dev/scripts/catalog-server
./install-prerequisites.sh --check
./install-prerequisites.sh
./install-prerequisites.sh
```

1. `--check` changes nothing. **Expected:** one line per requirement (`already ok` or `missing`) and a table; exit 1 if anything is missing.
2. The second command installs what is missing. **Expected:** `created (have X)` for each tool it installed and `already ok` for the rest; the table has no `FAILED`. sqlx-cli is compiled and takes several minutes.
3. The third command repeats it. **Expected:** `already ok` on every line and nothing created.

| Result | Meaning | What to do |
| --- | --- | --- |
| `FAILED` with `older than 14.0 on this machine` | the apt repository of this machine offers an older PostgreSQL | owner decision: another apt repository, or another machine image |
| `FAILED` with `sudo is needed and not installed` | an apt step needs root | run as root or install sudo |
| `FAILED` for `rustc` | rustup could not install the toolchain, or Rust from the system packages is on `PATH` first | read the line above the `FAILED` line; remove the system Rust and run again |

Tests: `bash tests/install-prerequisites.test.sh` (fake system tools on a private `PATH`; installs nothing).
**Expected:** `N passed, 0 failed`.

## setup-database.sh

Creates the PostgreSQL role and database `catalog` on the host cluster (settings in `database.conf`), keeps the
password in `/etc/novarc/catalog/DB.secrets` and writes `CATALOG_SYNC_DATABASE__URL` into `/etc/novarc/catalog/catalog.env`.
It also creates a second database `catalog_test` (same role, `DB_TEST_NAME`) for the PostgreSQL tests. The group `novarc` and
the directory `/etc/novarc/catalog` (root:novarc, mode 750) are created first, with the same names and `--system` as the package
postinst; both files are root:novarc mode 640. Files in `/etc/novarc/catalog` are written through sudo and read directly when the
login is in the group `novarc`, through sudo otherwise. Needs the cluster running (`install-prerequisites.sh` first).

```bash
cd ~/dev/scripts/catalog-server
./setup-database.sh --check
./setup-database.sh
./setup-database.sh
```

1. `--check` changes nothing. **Expected:** `already ...` or `missing` per step; exit 1 if anything is missing.
2. The second command creates what is missing. **Expected:** seven numbered lines ending in `verified` for the login check and `done: role catalog and databases catalog, catalog_test are ready`. It asks for your sudo password once.
3. The third command repeats it. **Expected:** `already ...` on every line and nothing created.

| Result | Meaning | What to do |
| --- | --- | --- |
| `[1/7] PostgreSQL is not reachable` | the cluster is stopped or on another port | run `install-prerequisites.sh`, or start the `postgresql` service |
| `role catalog exists but ... has no password for it` | the role exists and the secrets file does not hold its password | `./setup-database.sh --reset-password` |
| `login as catalog failed: the stored password does not match the role` | the secrets file and the role disagree | `./setup-database.sh --reset-password` |
| `is not ignored by git` | the env file is inside a git repository that does not ignore it | add it to that repository's `.gitignore` |

The password is never on a command line, in SQL text, in the server log or on the screen. Tests:
`bash tests/setup-database.test.sh` (fake `psql`, `sudo` and `pg_isready`). **Expected:** `N passed, 0 failed`.

## purge-catalog.sh

Returns the machine to "nothing installed" for the catalog, as far as it is safe. It removes only what the
configuration names (databases and role of `database.conf`, `/etc/novarc/catalog/DB.secrets`, the value of `ENV_KEY` in `/etc/novarc/catalog/catalog.env`) and the tools
that `install-prerequisites.sh` recorded in its manifest (`MANIFEST_FILE` in `prerequisites.conf`). A tool that was
already installed is not in the manifest and is never removed. Never touched: other databases and roles
(`swrdb_aggr`, `postgres`, templates), the PostgreSQL cluster and its data, the rustup toolchain and `~/.cargo`
of the real home, `~/.aws`, `.state/s3-discovery`, the group `novarc`, the directory `/etc/novarc/catalog` and other files in it.

```bash
cd ~/dev/scripts/catalog-server
./purge-catalog.sh --check
./purge-catalog.sh
./purge-catalog.sh --check
```

1. `--check` changes nothing and lists each item as `present`, `absent`, `kept` or `unknown`. **Expected:** exit 1 while something remains, exit 0 with `clean`. `unknown` means PostgreSQL could not be queried (stopped, or sudo needs a terminal); nothing is dropped then.
2. The second command prints the plan, asks for `purge catalog`, removes, then re-checks. **Expected:** one `removed` line per item and `purged: verified`. Anything else exits 1 with the plan of what is left.
3. The third command. **Expected:** exit 0 and `clean`. Run the purge again: `already clean`.

| Option | Effect |
| --- | --- |
| `--yes` | skips the `purge catalog` prompt |
| `--tool NAME` | also removes a cargo or rustup-component tool with no manifest row (for example `sqlx-cli` installed before the manifest existed); apt tools are refused |
| `--remove-postgresql` | also removes the PostgreSQL packages and service, only those the manifest lists, after a second typed phrase `remove postgresql` |
| `--scratch-home DIR` | removes a directory made by `install-prerequisites.sh --scratch-home` (needs its marker file); refuses the real home, its parents, the scripts repository, `/`, symbolic links and relative paths |

Refusals: `DB_NAME` or `DB_ROLE` set to a protected name, `DB_TEST_NAME` set to a protected name, a secrets or env file that
is a symbolic link or is not exactly `CONF_DIR/DB.secrets` or `CONF_DIR/catalog.env`, an apt removal that
would also remove other packages.

Repeatable test loop on a scratch home (system-wide steps are skipped there):

```bash
./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes
./install-prerequisites.sh --scratch-home "$HOME/scratch-catalog"
./purge-catalog.sh --scratch-home "$HOME/scratch-catalog" --yes
```

Tests: `bash tests/purge-catalog.test.sh` (fake `sudo`, `psql`, `apt-get`, `cargo`, `rustup`, `systemctl`).
**Expected:** `N passed, 0 failed`.

## catalog-report.sh

Prints what the catalog database holds, in eight plain-text sections: row counts, versions per source key and stage,
bundles with their newest version, pairs seen in several sources, artifact state, components, last sync runs, robots per bucket. Settings
in `database.conf` and `report.conf` (`REPORT_LIMIT`). Read only: SELECT inside a READ ONLY transaction on a read-only
session; the password stays in a temporary 0600 password file.

```bash
cd ~/dev/scripts/catalog-server
./catalog-report.sh
./catalog-report.sh --limit 50
./catalog-report.sh --robot novai-test
./catalog-report.sh --robot novai-test:ROBOT_ID
```

`--robot BUCKET` lists the robots of a bucket; `--robot BUCKET:ROBOT_ID` prints that robot's bundles, components and other software (what the catalog maps and what it does not). `./robot-seed.sh all` proves the bundle mapping on a synthetic robot. Steps and expected results: `docs/BUILD.md`, *Test the robot mapping*.

**Expected:** sections `== 1.` to `== 8.` and exit 0. A connection failure exits 1 with the next step. The newest
version follows the catalog-server rule (`X.Y.Z` above its `X.Y.Z-rcN`, integers compared; other shapes are counted in
`other_shape`, not ordered). Depends differences between sources are not stored per source, so section 4 shows sha256,
file name and size differences only. Tests: `bash tests/catalog-report.test.sh`. **Expected:** `N passed, 0 failed`.

## build.sh

Builds, tests, starts and inspects catalog-sync on this machine. Settings in `build.conf` and `database.conf`. Every
command prints one line per step and can be run again; AWS keys in the shell are ignored (unset for every aws, cargo and
sqlx call); the database URL comes from `/etc/novarc/catalog/catalog.env` and reaches child processes through their environment only.

```bash
cd ~/dev/scripts/catalog-server
./build.sh init
./build.sh test
./build.sh build --deb
./build.sh status
```

| Command | What it does |
| --- | --- |
| `init` | `install-prerequisites.sh`, `setup-database.sh`, the novarc access check, the migrations (`sqlx migrate run` only when pending), the AWS login for each profile of the sync config |
| `access` | the novarc access check alone |
| `migrate` | the migrations alone |
| `aws` | creates `/var/opt/novarc/.aws` (novarc:novarc 770, config 660) with the SSO session and the profiles copied from your own `~/.aws/config`, then the device-code login as novarc (`sudo -u novarc env HOME=/var/opt/novarc aws sso login --use-device-code --profile P`); nothing else in `/var/opt/novarc` is touched, and a home that novarc or the group cannot traverse is reported, not fixed |
| `install` | `sudo apt-get install` of the package built by `build --deb`; reinstalls when the installed binary differs from the built one; `already installed` otherwise |
| `build [--deb]` | `cargo build --workspace --release`; `--deb` also builds the package (`cargo deb`) |
| `format` | `cargo fmt --all`; `already formatted` when nothing changes |
| `test [--stage fmt\|lint\|unit\|integration\|audit]` | format check (`cargo fmt --all -- --check`), lint, unit and integration tests and the dependency audit; the PostgreSQL tests use `catalog_test`; one PASS/FAIL table; exit 1 if a row failed. The audit runs `cargo audit --deny warnings` (installed by `install-prerequisites.sh`) in the catalog-server repository. Accepted advisories are listed in `audit-accepted.txt` in that repository, one per line: `RUSTSEC-YYYY-NNNN \| reason \| review-by YYYY-MM-DD` (`#` comments); each is passed as `--ignore` and printed, a malformed entry or one past its review date fails the stage, and there is no other way to suppress an advisory |
| `status` | binary, database and migrations, service and timer (a failed last run is shown as such; `not installed` when the units are missing), the timer's enabled state (a disabled timer is warned about), its last and next run and the active interval (`packaged default` or `development override`), AWS login state |
| `start [--interval 30s\|1min\|default]` | AWS login, `daemon-reload` when systemd reports changed unit files, `reset-failed` of the service, then starts the timer; it never enables it and warns when the package left it disabled (fix: reinstall the package). The interval writes a drop-in under `/run/systemd/system/novarc-catalog-sync.timer.d` through a temp file and a rename (root:root 0644; a reboot clears it) |
| `stop` | stops the service, then the timer; the timer is stopped even when the service stop fails; never disables |
| `restart [--interval 30s\|1min\|default]` | AWS login, reload check, `reset-failed`, `systemctl restart` of the service (this runs a sync and waits for it; a run in progress is killed and started again), then `systemctl start` of the timer (never `restart`, which would reset its schedule); exit 1 if the run failed or the timer is not active afterwards |
| `trigger` | AWS login, reload check, `reset-failed`, then `systemctl start novarc-catalog-sync.service` once (waits for the one-shot, joins a run already in progress); prints the result and exit code and only that invocation's journal lines (`_SYSTEMD_INVOCATION_ID`); exit 1 if the unit failed. Checks the unit file, the service user and the sandbox settings, which `run` does not |
| `logs [--lines N] [--follow] [--files-only\|--journal-only]` | the file of the latest day (`catalog-sync_YYYY-MM-DD.log`, picked by the date in its name; other names are ignored) in the repository `logs/` and in `/var/log/novarc/catalog`, and the journal of the service |
| `logout` | `aws sso logout` as novarc: removes the cached SSO tokens and credentials of every profile (it cannot do one); `already logged out of every profile` when none is logged in; `./build.sh aws` logs in again |
| `deny KEY [--profile P]` | denied-bucket test: sets `aws_profile` of `[robot_data.KEY]` in the installed config to `P` (default `ROBOT_DENY_PROFILE`, `ota3-dev`); backup first, no other line changes, `already uses profile P` when set; `./build.sh run` then shows `F` above 0 for that bucket only |
| `allow` | sets the `[robot_data.<key>]` profiles of the installed config back to the repo config's (backup first; `already as in the repository config`) |
| `config` | adds the repo config's `aws_profile` lines (`ota3-dev` on `unstable-packages` and `artifacts.dev`; `ota3-prod` on `staging-packages`, `prod-packages` and `artifacts.prod`) to the installed `/etc/novarc/catalog/catalog-sync.toml`; backup `catalog-sync.toml.bak-<UTC time>` first, file stays `root:novarc 0640`, no other line changes, a different existing `aws_profile` is kept and reported, `already has the aws_profile lines` when present; laptop only (EC2 uses the instance role); runs by itself before the AWS steps of `init`, `start` and `run` |
| `run [--force] [--source KEY]` | AWS login, then a one-off sync as the service user: `sudo -u novarc /usr/bin/catalog-sync --config /etc/novarc/catalog/catalog-sync.toml`; only `--force` and `--source KEY` are passed through; `not installed` (exit 1) when the binary, the user or the config is missing |
| `deploy` | on hold |

The novarc access check in `init` reports: the user `novarc` (the package creates it), the group `novarc`, whether your user
is a member (added with `sudo usermod -aG` when not, and `member, new login needed` while the session predates the
group), and for `/etc/novarc/catalog`, `DB.secrets` and `catalog.env`: owner, group, mode and extended ACLs (`getfacl`; a mask that
removes group read fails the check). Tests: `bash tests/build.test.sh`. **Expected:** `N passed, 0 failed`.

## e2e.sh

Runs every phase in order, from the prerequisites to the first real sync, status and report, and stops at the first failure
(`--list`, `--from PHASE`, `--only P,Q`, `--yes`). `purge-catalog.sh` is never called. The procedure for the owner, with
expected results, is in [docs/E2E-RUN.md](docs/E2E-RUN.md). Tests: `bash tests/e2e.test.sh`.

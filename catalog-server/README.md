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
password in `novhub-local-stack/.state/secrets/catalog/DB.secrets` and writes `CATALOG_SYNC_DATABASE__URL` into
the `.env` of the catalog-server repository. Needs the cluster running (`install-prerequisites.sh` first).

```bash
cd ~/dev/scripts/catalog-server
./setup-database.sh --check
./setup-database.sh
./setup-database.sh
```

1. `--check` changes nothing. **Expected:** `already ...` or `missing` per step; exit 1 if anything is missing.
2. The second command creates what is missing. **Expected:** six numbered lines ending in `verified` for the login check and `done: role catalog and database catalog are ready`. It asks for your sudo password once.
3. The third command repeats it. **Expected:** `already ...` on every line and nothing created.

| Result | Meaning | What to do |
| --- | --- | --- |
| `[1/6] PostgreSQL is not reachable` | the cluster is stopped or on another port | run `install-prerequisites.sh`, or start the `postgresql` service |
| `role catalog exists but ... has no password for it` | the role exists and the secrets file does not hold its password | `./setup-database.sh --reset-password` |
| `login as catalog failed: the stored password does not match the role` | the secrets file and the role disagree | `./setup-database.sh --reset-password` |
| `is not ignored by git` | the env file is inside a git repository that does not ignore it | add it to that repository's `.gitignore` |

The password is never on a command line, in SQL text, in the server log or on the screen. Tests:
`bash tests/setup-database.test.sh` (fake `psql`, `sudo` and `pg_isready`). **Expected:** `N passed, 0 failed`.

## purge-catalog.sh

Returns the machine to "nothing installed" for the catalog, as far as it is safe. It removes only what the
configuration names (database and role of `database.conf`, the secrets file, the value of `ENV_KEY`) and the tools
that `install-prerequisites.sh` recorded in its manifest (`MANIFEST_FILE` in `prerequisites.conf`). A tool that was
already installed is not in the manifest and is never removed. Never touched: other databases and roles
(`swrdb_aggr`, `postgres`, templates), the PostgreSQL cluster and its data, the rustup toolchain and `~/.cargo`
of the real home, `~/.aws`, other `.state/secrets` entries, `.state/s3-discovery`.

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

Refusals: `DB_NAME` or `DB_ROLE` set to a protected name, a secrets file that is a symbolic link or outside
`novhub-local-stack/.state/secrets/catalog/DB.secrets`, an env file that is a symbolic link, an apt removal that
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

Prints what the catalog database holds, in seven plain-text sections: row counts, versions per source key and stage,
bundles with their newest version, pairs seen in several sources, artifact state, components, last sync runs. Settings
in `database.conf` and `report.conf` (`REPORT_LIMIT`). Read only: SELECT inside a READ ONLY transaction on a read-only
session; the password stays in a temporary 0600 password file.

```bash
cd ~/dev/scripts/catalog-server
./catalog-report.sh
./catalog-report.sh --limit 50
```

**Expected:** sections `== 1.` to `== 7.` and exit 0. A connection failure exits 1 with the next step. The newest
version follows the catalog-server rule (`X.Y.Z` above its `X.Y.Z-rcN`, integers compared; other shapes are counted in
`other_shape`, not ordered). Depends differences between sources are not stored per source, so section 4 shows sha256,
file name and size differences only. Tests: `bash tests/catalog-report.test.sh`. **Expected:** `N passed, 0 failed`.

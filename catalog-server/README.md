# catalog-server: scripts

Scripts for the catalog server that live outside its own repository. Each script prints its usage with `--help`. Every procedure is owned by one document; this file only says which.

Run all commands from `~/dev/scripts/catalog-server`.

## Scripts

| Script | Purpose | Procedure and expected results |
|--------|---------|--------------------------------|
| `install-prerequisites.sh` | Installs and verifies the tools listed in `prerequisites.conf`. | [docs/INSTALL-PREREQUISITES.md](docs/INSTALL-PREREQUISITES.md) |
| `setup-database.sh` | Creates the PostgreSQL role, the databases `catalog` and `catalog_test`, the secrets file and the env file. | [docs/DATABASE.md](docs/DATABASE.md), section 2 |
| `build.sh` | Builds, tests, packages, installs, runs and controls `catalog-sync` on this machine; applies the migrations; AWS login of the service user; the denied-bucket test (`deny`, `allow`). | [docs/BUILD.md](docs/BUILD.md) |
| `catalog-report.sh` | Read-only report of the catalog database; `--robot` prints one robot or the robots of a bucket. | [docs/DATABASE.md](docs/DATABASE.md), section 4 |
| `robot-seed.sh` | Seeds one synthetic robot, proves the bundle mapping on the robot views, removes it. | [docs/DATABASE.md](docs/DATABASE.md), section 6 |
| `purge-catalog.sh` | Drops the databases and the role and removes the tools the installer recorded. | [docs/DATABASE.md](docs/DATABASE.md), section 7; the start-from-zero sequence is in [docs/BUILD.md](docs/BUILD.md) |
| `e2e.sh` | Runs every phase from the prerequisites to the first real sync, the robot proof, status and report. Never calls `purge-catalog.sh`. | [docs/E2E-RUN.md](docs/E2E-RUN.md) |
| `commit-catalog.sh` | Stages and commits the catalog-server script changes in groups (`--help`). | `--help` |

`protected-lib.sh` is sourced by the scripts above (reads of `/etc/novarc/catalog` through sudo); it is not run.

## Settings

| File | Read by |
|------|---------|
| `database.conf` | `setup-database.sh`, `build.sh`, `catalog-report.sh`, `robot-seed.sh`, `purge-catalog.sh` |
| `build.conf` | `build.sh` (keys listed in [docs/BUILD.md](docs/BUILD.md), section 6) |
| `prerequisites.conf` | `install-prerequisites.sh`, `purge-catalog.sh` |
| `report.conf` | `catalog-report.sh` |
| `robot-seed.conf` | `robot-seed.sh` |

## Which document when

| I want to | Go to |
|-----------|-------|
| Set up a laptop from nothing | [docs/BUILD.md](docs/BUILD.md), *First time on a laptop*, or run `e2e.sh` ([docs/E2E-RUN.md](docs/E2E-RUN.md)) |
| Build, test, run, control the service | [docs/BUILD.md](docs/BUILD.md) |
| Test the robot mapping | [docs/BUILD.md](docs/BUILD.md), *Test the robot mapping* |
| See what the database holds, understand the robot views | [docs/DATABASE.md](docs/DATABASE.md) |
| Start again from zero | [docs/BUILD.md](docs/BUILD.md), *Start again from zero* |

## Tests

Every script has a test in `tests/` that runs it against fake system commands and touches nothing real: `bash tests/<script>.test.sh`. **Expected:** the last line reads `passed N, failed 0` (or `N passed, 0 failed`).

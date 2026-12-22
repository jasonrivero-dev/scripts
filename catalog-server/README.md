# catalog-server: scripts

Scripts for the catalog server that live outside its own repository. Each script prints its usage with `--help`. Every procedure is owned by one document; this file only says which.

Run all commands from `~/dev/scripts/catalog-server`.

## Scripts

| Script | Purpose | Procedure and expected results |
|--------|---------|--------------------------------|
| `./install-prerequisites.sh` | Installs and verifies the tools listed in `prerequisites.conf`. | [docs/INSTALL-PREREQUISITES.md](docs/INSTALL-PREREQUISITES.md) |
| `./setup-database.sh` | Creates the PostgreSQL role, the databases `catalog` and `catalog_test`, the secrets file and the env file. | [docs/DATABASE.md](docs/DATABASE.md), section 2 |
| `./cat-ctl.sh` | Builds, tests, packages, installs, runs and controls `catalog-sync` on this machine; applies the migrations; AWS login of the service user; the denied-bucket test (`deny`, `allow`). | [docs/CAT-CTL.md](docs/CAT-CTL.md) |
| `./catalog-report.sh` | Read-only report of the catalog database; `--robot` prints one robot or the robots of a bucket. | [docs/DATABASE.md](docs/DATABASE.md), section 4 |
| `./api-e2e.sh` | Restarts the packaged read API service, reads the synthetic robot through `POST /robots/batch` and removes the robot. | [docs/E2E-RUN.md](docs/E2E-RUN.md), phase 16 |
| `./robot-seed.sh` | Seeds one synthetic robot, proves the bundle mapping on the robot views, removes it. | [docs/DATABASE.md](docs/DATABASE.md), section 5 |
| `./robot-mock.sh` | Generates mock robot reports of every kind (one bundle, three bundles, no bundle, distro only) and loads them into the bucket `synthetic-mock`; `show`, `verify`, `remove`. | [docs/DATABASE.md](docs/DATABASE.md), section 6 |
| `./api-keys.sh`, `./api-token.sh` | Create the signing key pair and the signed test token for the catalog read API. | [docs/API.md](docs/API.md) |
| `./setup-api-role.sh` | Creates the read-only role `catalog_api` (SELECT on ten tables and views) and proves it cannot write. | [docs/API.md](docs/API.md), section 4 |
| `./api-setup.sh` | Installs the API public key, config and env file in `/etc/novarc/catalog`. | [docs/API.md](docs/API.md), section 2 |
| `./api-install.sh`, `./api-run.sh`, `./api-client.sh` | Install the built server binary where `novarc` can execute it; run the read API server as `novarc`; call its three routes with the test token. | [docs/API.md](docs/API.md), section 2 |
| `./web-test/web-test.sh` | Builds and runs the web test server and page for the read API; `--check` reports what is missing. | [web-test/docs/WEB-TEST.md](web-test/docs/WEB-TEST.md) |
| `./purge-catalog.sh` | Drops the databases and the role and removes the tools the installer recorded. | [docs/DATABASE.md](docs/DATABASE.md), section 8; the start-from-zero sequence is in [docs/BUILD.md](docs/BUILD.md) |
| `./e2e.sh` | Runs every phase from the prerequisites to the first real sync, the robot proof, the read API check, status and report. Never calls `./purge-catalog.sh`. | [docs/E2E-RUN.md](docs/E2E-RUN.md) |
| `./commit-catalog.sh` | Stages and commits the catalog-server script changes in groups (`--help`). | `--help` |

`protected-lib.sh` is sourced by the scripts above (reads of `/etc/novarc/catalog` through sudo) and `api-lib.sh` by the API scripts; neither is run.

## Settings

| File | Read by |
|------|---------|
| `database.conf` | `./setup-database.sh`, `./cat-ctl.sh`, `./catalog-report.sh`, `./robot-seed.sh`, `./purge-catalog.sh` |
| `cat-ctl.conf` | `./cat-ctl.sh` (keys listed in [docs/CAT-CTL.md](docs/CAT-CTL.md), section 6) |
| `prerequisites.conf` | `./install-prerequisites.sh`, `./purge-catalog.sh` |
| `api.conf` | `./api-keys.sh`, `./api-token.sh`, `./api-setup.sh`, `./setup-api-role.sh`, `./api-client.sh`, `./api-install.sh`, `./api-run.sh`, `./cat-ctl.sh` (role name and secrets file) |
| `web-test/web-test.conf` | `./web-test/web-test.sh` (also reads `api.conf`) |
| `report.conf` | `./catalog-report.sh` |
| `robot-seed.conf` | `./robot-seed.sh` |
| `robot-mock.conf`, `robot-mock.words` | `./robot-mock.sh` (the words file feeds the generated package names) |

## Which document when

| I want to | Go to |
|-----------|-------|
| Set up a laptop from nothing | [docs/BUILD.md](docs/BUILD.md), *First time on a laptop*, or run `./e2e.sh` ([docs/E2E-RUN.md](docs/E2E-RUN.md)) |
| Build, test, run, control the service | [docs/BUILD.md](docs/BUILD.md) |
| Test the robot mapping | [docs/BUILD.md](docs/BUILD.md), *Test the robot mapping* |
| See what the database holds, understand the robot views | [docs/DATABASE.md](docs/DATABASE.md) |
| Run the read API locally and call it | [docs/API.md](docs/API.md) |
| Look at the read API results in a browser | [web-test/docs/WEB-TEST.md](web-test/docs/WEB-TEST.md) |
| Start again from zero | [docs/BUILD.md](docs/BUILD.md), *Start again from zero* |

## Tests

Every script has a test in `tests/` that runs it against fake system commands and touches nothing real: `bash tests/<script>.test.sh`. **Expected:** the last line reads `passed N, failed 0` (or `N passed, 0 failed`).

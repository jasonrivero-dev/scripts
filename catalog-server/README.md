# catalog-server: scripts

Scripts for the catalog server that live outside its own repository. Each script prints its usage with `--help`. Every procedure is owned by one document; this file only says which.

Run all commands from `~/dev/scripts/catalog-server`.

## Scripts

| Script | Purpose | Procedure and expected results |
|--------|---------|--------------------------------|
| `./install-prerequisites.sh` | Installs and verifies the tools listed in `prerequisites.conf`. | [docs/INSTALL-PREREQUISITES.md](docs/INSTALL-PREREQUISITES.md) |
| `./local-install.sh` | Installs the catalog on this machine with the packaged installer (database, read-only role, secrets, config); `--check` reports. | [docs/DATABASE.md](docs/DATABASE.md), section 2 |
| `./local-test-db.sh` | Creates the test database `catalog_test` the integration tests use (the installer does not). | [docs/DATABASE.md](docs/DATABASE.md), section 2 |
| `./cat-ctl.sh` | Builds, tests, packages, installs, runs and controls `catalog-sync` on this machine; applies the migrations; AWS login of the service user; the denied-bucket test (`deny`, `allow`). | [docs/CAT-CTL.md](docs/CAT-CTL.md) |
| `./catalog-host.sh` | Installs the packaged catalog on the catalog host over ssh and checks it: `check`, `aws-cli`, `install`, `config`, `token`, `status`, `start`, `stop`, `restart`, `logs`, `purge`. | [docs/CATALOG-HOST.md](docs/CATALOG-HOST.md) |
| `./installer-e2e.sh`, `./installer-preflight.sh` | Runs the packaged installer through its cases on the catalog host over ssh and removes the catalog from it (wipes the host; `./e2e.sh --only installer`); the pre-flight checks first that it can start. | [docs/INSTALLER-E2E.md](docs/INSTALLER-E2E.md) |
| `./catalog-report.sh` | Read-only report of the catalog database; `--robot` prints one robot or the robots of a bucket. | [docs/DATABASE.md](docs/DATABASE.md), section 4 |
| `./robot-verify.sh` | Compares every robot's report on S3 with what the catalog stored for it; reads only. | [guides/TEST-LAPTOP-ROBOT-DATA.md](guides/TEST-LAPTOP-ROBOT-DATA.md) |
| `./api-e2e.sh` | Restarts the packaged read API service, reads the synthetic robot through `POST /robots/batch` and removes the robot. | [docs/E2E-RUN.md](docs/E2E-RUN.md), phase 16 |
| `./robot-seed.sh` | Seeds one synthetic robot, proves the bundle mapping on the robot views, removes it. | [docs/DATABASE.md](docs/DATABASE.md), section 5 |
| `./robot-mock.sh` | Generates mock robot reports of every kind (one bundle, three bundles, no bundle, distro only, Windows) and loads them into the bucket `synthetic-mock`; `show`, `verify`, `remove`. | [docs/DATABASE.md](docs/DATABASE.md), section 6 |
| `./api-keys.sh`, `./api-token.sh` | Create the signing key pair and the signed test token for the catalog read API. | [docs/API.md](docs/API.md) |
| `./api-run.sh`, `./api-client.sh` | Run the read API server as `novarc`; call its three routes with the test token. | [docs/API.md](docs/API.md), section 2 |
| `./web-test/web-test.sh` | Builds and runs the web test server and page for the read API; `--check` reports what is missing. | [web-test/docs/WEB-TEST.md](web-test/docs/WEB-TEST.md) |
| `./purge-catalog.sh` | Drops the databases and the role and removes the tools the installer recorded. | [docs/DATABASE.md](docs/DATABASE.md), section 8; the start-from-zero sequence is in [docs/CAT-CTL.md](docs/CAT-CTL.md), *Reset and Rebuild From Zero* |
| `./e2e.sh` | Runs every phase from the prerequisites to the first real sync, the robot proof, the read API check, status and report. Never calls `./purge-catalog.sh`. | [docs/E2E-RUN.md](docs/E2E-RUN.md) |
| `./commit-catalog.sh` | Stages and commits the catalog-server script changes in groups (`--help`). | `--help` |

`protected-lib.sh` is sourced by the scripts above (reads of `/etc/novarc/catalog` through sudo) and `api-lib.sh` by the API scripts; neither is run.

## Settings

| File | Read by |
|------|---------|
| `database.conf` | `./local-install.sh`, `./local-test-db.sh`, `./cat-ctl.sh`, `./catalog-report.sh`, `./robot-verify.sh`, `./robot-seed.sh`, `./purge-catalog.sh` |
| `cat-ctl.conf` | `./cat-ctl.sh` (keys listed in [docs/CAT-CTL.md](docs/CAT-CTL.md), section 6) |
| `catalog-host.conf` | `./catalog-host.sh` (keys listed in [docs/CATALOG-HOST.md](docs/CATALOG-HOST.md), section Settings), `./cat-ctl.sh deploy` |
| `installer-e2e.conf` | `./installer-e2e.sh`, `./installer-preflight.sh` (also read `catalog-host.conf`, `cat-ctl.conf`, `api.conf`) |
| `prerequisites.conf` | `./install-prerequisites.sh`, `./purge-catalog.sh` |
| `api.conf` | `./api-keys.sh`, `./api-token.sh`, `./api-client.sh`, `./api-run.sh`, `./local-install.sh`, `./cat-ctl.sh` (role name and secrets file) |
| `web-test/package/package.conf` | `./cat-ctl.sh build --deb`, `./catalog-host.sh` (the web test app on the host) |
| `web-test/web-test.conf` | `./web-test/web-test.sh` (also reads `api.conf` and `cat-ctl.conf`) |
| `report.conf` | `./catalog-report.sh` |
| `robot-verify.conf` | `./robot-verify.sh` |
| `robot-seed.conf` | `./robot-seed.sh` |
| `robot-mock.conf`, `robot-mock.words`, `robot-mock.windows` | `./robot-mock.sh` (the words file feeds the generated package names; the Windows file is the program list of a Windows robot) |

## Which document when

| I want to | Go to |
|-----------|-------|
| Set up a laptop from nothing | [docs/CAT-CTL.md](docs/CAT-CTL.md), *First-Time Laptop Bootstrap*, or run `./e2e.sh` ([docs/E2E-RUN.md](docs/E2E-RUN.md)) |
| Build, test, run, control the service | [docs/CAT-CTL.md](docs/CAT-CTL.md) |
| Test the robot mapping | [docs/CAT-CTL.md](docs/CAT-CTL.md), *Robot Mapping Verification Procedure* |
| See what the database holds, understand the robot views | [docs/DATABASE.md](docs/DATABASE.md) |
| Install and control the catalog on its host | [docs/CATALOG-HOST.md](docs/CATALOG-HOST.md); creating the host: [guides/TEST-EC2-CATALOG.md](guides/TEST-EC2-CATALOG.md) |
| Follow a test guide, on the laptop or on EC2 | [guides/README.md](guides/README.md), the start page of all guides |
| Create the AWS roles of the host (once) | [docs/CATALOG-HOST-ROLES.md](docs/CATALOG-HOST-ROLES.md) |
| Run the read API locally and call it | [docs/API.md](docs/API.md) |
| Look at the read API results in a browser | [web-test/docs/WEB-TEST.md](web-test/docs/WEB-TEST.md) |
| Start again from zero | [docs/CAT-CTL.md](docs/CAT-CTL.md), *Reset and Rebuild From Zero* |

## Tests

Every script has a test in `tests/` that runs it against fake system commands and touches nothing real: `bash tests/<script>.test.sh`. **Expected:** the last line reads `passed N, failed 0` (or `N passed, 0 failed`).

# PRD: Catalog host script

**Status:** Draft
**Author:** SCRIPT HUB-111
**Date:** 2026-12-17 (rewritten 2026-12-23 for the packaged host installer: server package, step 0, purge, start/stop/restart, deploy)
**Tickets:** HUB-111, HUB-130
**Track:** Standard
**Related TRD:** [TRD.md](TRD.md)

---

## Problem Statement

RFC-049 Decision G puts the catalog server on its own EC2 host. Everything the host needs (dependencies, accounts, database, migrations, service control) ships in the two packages and their own installer, `catalog-install` and `catalog-ctl` (HOST-30 to HOST-34); no script of this repository is copied to a host. This script uploads the packages, prepares the AWS side, runs the installer and checks the result. Today the catalog sync runs only on the developer laptop, set up by `./cat-ctl.sh`, which assumes a laptop (device-code SSO, the service user's own home). Nothing sets up a server host. Without a script, the host is set up by hand, the result differs between dev and production, and a half-finished setup cannot be told apart from a finished one.

Decisions behind this PRD are in the decision tracker: HOST-4 (access), HOST-5 (role ARNs), HOST-6 (database), HOST-9 (success), HOST-12 (scope), HOST-13 (constraints), HOST-14 (understanding confirmed), HOST-28 (public key only), HOST-30 to HOST-34 (packaged installer), HOST-35 (AWS CLI in step 0), PROC-4 (server package), HOST-10 (deploy hook).

## Users & Personas

| Persona | Description | Primary Need |
|---------|-------------|--------------|
| Operator | The developer who runs the script from the laptop against a catalog host | Install, configure and check a host with one command each, and run it again after a failure with the same result |
| Reviewer | A teammate who checks that dev and production hosts match | Read one conf file and one `status` output to see what a host holds |

## Goals

1. `./catalog-host.sh install` run twice on a host prints only `created` lines the first time and only `already ...` lines the second time.
2. `./catalog-host.sh status` reports, for one host, the installed package version, the config file mode and owner, whether each bucket is readable, whether the sync is scheduled and the result of one sync run.
3. Every environment value (host alias, transport, role ARNs) comes from one conf file, and an empty required value stops the script with a one-line message naming the entry, with no stack trace.

## Non-Goals (Explicitly Out of Scope)

- Creating any AWS resource: instance, account, IAM role, security group.
- TLS or Caddy in front of the server, except on the dev host ([web-test-host](../web-test-host/PRD.md)).
- RDS.
- Building the `.deb` in CI.
- Creating or rotating the token key; `install` hands only the public half to the host installer (HOST-28).
- Running any script of this repository on a host, or installing a tool on a host by hand, except the AWS CLI installed by step 0.
- The test database `catalog_test` on the catalog host (HOST-33); the laptop gets it from its own step (laptop story).
- An ssm transport. Only the single function that ssm can replace later is in scope.

## User Stories

### Must Have (P0)

- As an Operator, I want `./catalog-host.sh check` to list what the host is missing so that I know what `install` will do.
- As an Operator, I want `./catalog-host.sh aws-cli` (step 0) to install the AWS CLI v2 on the host after a signature check, so that the host can read the buckets (HOST-35).
- As an Operator, I want `./catalog-host.sh install` to upload both `.deb` files built by `./cat-ctl.sh build --deb` and the token public key, install the packages and run the packaged installer, so that one command leaves a working catalog server and sync (PROC-4, HOST-30 to HOST-34).
- As an Operator, I want `./catalog-host.sh config` to give the host read-only access to every robot and repository bucket, from the conf file, so that the sync reads them all.
- As an Operator, I want both services to run as the service user `novarc`, checked by `install` and `status`, so that the host follows the company account rule.
- As an Operator, I want `./catalog-host.sh purge` to remove the packages, and `purge --database` also the data, so that I can repeat a clean install.
- As an Operator, I want `./catalog-host.sh start|stop|restart [server|sync|all]` so that I can shut the services down and bring them back without logging in.
- As an Operator, I want `./cat-ctl.sh deploy` to build the packages and call `./catalog-host.sh install` so that a rebuild reaches the host with one command (HOST-10).
- As an Operator, I want `./catalog-host.sh status` to show the host state, including the package version next to the version of the `.deb` on the laptop, so that I can confirm success and see a stale host without logging in.
- As an Operator, I want every step to print `already ...` when nothing changed so that I can run the script again after a failure.
- As an Operator, I want no secret on a command line, in a log or on screen so that the host credentials stay private.

### Should Have (P1)

- As an Operator, I want `./catalog-host.sh logs [server|sync|all] [--lines N] [--follow]` to print the latest log lines of the services without logging in, so that I can monitor them remotely.
- As an Operator, I want an end-to-end phase `installer` that I run on the catalog host (`catalog-dev`), so that the packaged installer is proven on a real host.
- As an Operator, I want my laptop to get its local catalog database from the same packaged installer, plus one small step for `catalog_test`, and the replaced scripts removed in the same change, so that no second copy of the host setup remains.
- As an Operator, I want to start, stop, restart, inspect and uninstall the catalog on my laptop with the same words as on the host, so that I can repeat a clean install in both places.
- As a Reviewer, I want dev and production entries in the same conf file so that the two hosts are described the same way.
- As an Operator, I want a scenario document with one step table per scenario so that I can run, check and undo a host setup in order.

### Nice to Have (P2)

None.

## Acceptance Criteria

- GIVEN a host with no AWS CLI, WHEN `./catalog-host.sh aws-cli` runs, THEN the signature of the download is checked against the pinned key before anything is installed, the CLI is installed, and a second run prints `already ...`.
- GIVEN a host with no package and working AWS profiles, WHEN `./catalog-host.sh install` runs, THEN each step prints `created ...` and the exit code is 0.
- GIVEN the same host, WHEN `./catalog-host.sh install` runs again, THEN every step prints `already ...`, nothing on the host changes and the exit code is 0.
- GIVEN a host whose AWS profiles give no credentials, WHEN `./catalog-host.sh install` runs, THEN it returns the installer's exit code 11 with the profile named and the database is untouched.
- GIVEN a host with no package, WHEN `./catalog-host.sh check` runs, THEN it lists each missing item, changes nothing and exits non-zero.
- GIVEN an installed host, WHEN `./catalog-host.sh status` runs, THEN the package version equals the `.deb` version, the config is mode 0640 owned by root and group `novarc`, the sync is scheduled (its timer is enabled and active), and one sync run exits 0 and reports data for each of the four robot buckets.
- GIVEN a host with the packages and no database, WHEN `./catalog-host.sh install` runs, THEN the database exists, its connection setting is on the host, and one sync run can store data.
- GIVEN a host with no packages, WHEN `./catalog-host.sh install` runs, THEN both packages are installed, the server answers on its loopback port with HTTP 401 to a request without a token, the units `User` is `novarc` and their processes belong to `novarc`.
- GIVEN an installed host, WHEN `./catalog-host.sh purge` runs, THEN both packages are removed, the database remains, and a second `purge` prints only `already ...`; WHEN `purge --database` runs, THEN the data and the install-made files are removed first.
- GIVEN an installed host, WHEN `./catalog-host.sh stop` runs, THEN the server and the sync timer are inactive; WHEN `start` runs, THEN both are active; `restart server` touches only the server.
- GIVEN any command, WHEN it runs, THEN no script of this repository runs on the host and no tool is installed on it except the AWS CLI by `aws-cli`.
- GIVEN an installed host, WHEN `./catalog-host.sh logs` runs, THEN the latest lines of both services print, `--lines N` limits each service to N lines, and the exit code is the one of `catalog-ctl logs`.
- GIVEN the built packages, the role ARNs and the test token, WHEN `./e2e.sh --only installer` runs on the catalog host, THEN every case of `docs/INSTALLER-E2E.md` passes and the host is left without the catalog.
- GIVEN a laptop with the built packages and the token public key, WHEN the `laptop-install` phase of `./e2e.sh` runs, THEN both packages are installed, the packaged installer ran, `catalog_test` exists with the read-only role holding CONNECT, and a second run prints only `already ...`.
- GIVEN the laptop flow runs on the packaged installer, WHEN the replaced scripts are removed, THEN every test script of `catalog-server/` still passes, no file of the repository refers to a deleted script, and the report names each deleted file and each removed setting key.
- GIVEN the packages are installed on the laptop, WHEN `./cat-ctl.sh stop server`, `start server`, `restart server`, `status server` and `logs server` run, THEN each acts on the REST server and returns its result; WHEN `./cat-ctl.sh purge` runs, THEN both packages are removed and the data stays; WHEN `purge --database` runs, THEN the data, `catalog_test` included, is removed first; a second run prints `already removed`.
- GIVEN a built `.deb` pair, WHEN `./cat-ctl.sh deploy` runs, THEN it builds both packages and runs `./catalog-host.sh install` for the chosen env.
- GIVEN a conf file with dev and prod rows, WHEN `./catalog-host.sh --env prod check` runs, THEN it uses only the prod host row and the prod profile rows.
- GIVEN valid role ARNs for every profile, WHEN `./catalog-host.sh config` runs, THEN the profile file is written for the service user and every profile gives credentials; WHEN it runs again, THEN it prints `already ...` and changes nothing.
- GIVEN a host whose packaged sync config has no `aws_profile` lines, WHEN `./catalog-host.sh install` runs, THEN the `aws_profile` lines of the repository config are added to the host config before the installer runs, every other line stays, a backup is kept, and a second run prints `already ...`.
- GIVEN a role ARN entry with no value in the conf file, WHEN `./catalog-host.sh config` runs, THEN the script stops before any change and prints a one-line message naming the empty entry.
- GIVEN any command, WHEN it runs, THEN no AWS key, token or database password appears in its arguments, output or log file.
- GIVEN `--help` or `-h`, WHEN the script runs, THEN it prints the commands, the conf file and an example, and exits 0.
- GIVEN `docs/CATALOG-HOST.md`, WHEN each `./catalog-host.sh` line in it runs with `--help` or against the test host, THEN it runs without error and every Expected text equals the real output.
- GIVEN no real host, WHEN the test script runs every command, THEN each acceptance criterion above holds.

## Constraints

- **Deadline:** none
- **Tech stack:** plain Bash in `catalog-server/`, reusing `./cat-ctl.sh build --deb`; no new tool
- **Dependencies:** a host reachable by ssh and scp with a host alias from the conf file; six role ARNs (four robot buckets, two OTA3 accounts) created on the AWS side and not yet existing; the `novarc-catalog-sync` and `novarc-catalog-server` packages with `catalog-install` and `catalog-ctl` (built and committed in the catalog-server repository); PostgreSQL on the instance for dev, with RDS for production decided later
- **Other:** dev host in the `novai-dev` account, production host in its own AWS account; until a host exists, only tests that need no real host run; the owner runs every live step

## Open Questions

> Must be empty (all answered) before TRD generation begins.

- [x] Success check: HOST-9
- [x] Scope: HOST-12
- [x] Constraints: HOST-13
- [x] Host access and name: HOST-4
- [x] Role ARNs: HOST-5
- [x] Production database: HOST-6

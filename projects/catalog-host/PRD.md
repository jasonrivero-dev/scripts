# PRD: Catalog host script

**Status:** Draft
**Author:** SCRIPT HUB-111
**Date:** 2026-12-17
**Tickets:** HUB-111, HUB-130
**Track:** Standard
**Related TRD:** Not yet created

---

## Problem Statement

RFC-049 Decision G puts the catalog server on its own EC2 host, set up by idempotent scripts that copy the package to the host and install it. Today the catalog sync runs only on the developer laptop, set up by `./build.sh`, which assumes a laptop (device-code SSO, the service user's own home). Nothing sets up a server host. Without a script, the host is set up by hand, the result differs between dev and production, and a half-finished setup cannot be told apart from a finished one.

Decisions behind this PRD are in the decision tracker: HOST-4 (access), HOST-5 (role ARNs), HOST-6 (database), HOST-9 (success), HOST-12 (scope), HOST-13 (constraints), HOST-14 (understanding confirmed).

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
- TLS or Caddy in front of the server.
- RDS.
- Building the `.deb` in CI.
- Installing the REST server (`novarc-catalog-server`); a later version adds it when the package exists.
- Creating or rotating the token key.
- An ssm transport. Only the single function that ssm can replace later is in scope.

## User Stories

### Must Have (P0)

- As an Operator, I want `./catalog-host.sh check` to list what the host is missing so that I know what `install` will do.
- As an Operator, I want `./catalog-host.sh install` to upload the `.deb` built by `./build.sh build --deb` and install it so that the host runs the same package as the laptop build.
- As an Operator, I want `./catalog-host.sh config` to give the host read-only access to every robot and repository bucket, from the conf file, so that the sync reads them all.
- As an Operator, I want `./catalog-host.sh install` to leave the host database ready so that a sync run can store its data.
- As an Operator, I want `./catalog-host.sh status` to show the host state so that I can confirm success without logging in.
- As an Operator, I want every step to print `already ...` when nothing changed so that I can run the script again after a failure.
- As an Operator, I want no secret on a command line, in a log or on screen so that the host credentials stay private.

### Should Have (P1)

- As a Reviewer, I want dev and production entries in the same conf file so that the two hosts are described the same way.
- As an Operator, I want a scenario document with one step table per scenario so that I can run, check and undo a host setup in order.

### Nice to Have (P2)

- As an Operator, I want `status` to print the version of the `.deb` found on the laptop next to the installed version so that a stale host is visible.

## Acceptance Criteria

- GIVEN a host with no package, WHEN `./catalog-host.sh install` runs, THEN each step prints `created ...` and the exit code is 0.
- GIVEN the same host, WHEN `./catalog-host.sh install` runs again, THEN every step prints `already ...`, nothing on the host changes and the exit code is 0.
- GIVEN a host with no package, WHEN `./catalog-host.sh check` runs, THEN it lists each missing item, changes nothing and exits non-zero.
- GIVEN an installed host, WHEN `./catalog-host.sh status` runs, THEN the package version equals the `.deb` version, the config is mode 0640 owned by root and group `novarc`, the sync is scheduled (its timer is enabled and active), and one sync run exits 0 and reports data for each of the four robot buckets.
- GIVEN a host with the package and no database, WHEN `./catalog-host.sh install` runs, THEN the database exists, its connection setting is on the host, and one sync run can store data.
- GIVEN a conf file with dev and prod rows, WHEN `./catalog-host.sh --env prod check` runs, THEN it uses only the prod host row and the prod profile rows.
- GIVEN a role ARN entry with no value in the conf file, WHEN `./catalog-host.sh config` runs, THEN the script stops before any change and prints a one-line message naming the empty entry.
- GIVEN any command, WHEN it runs, THEN no AWS key, token or database password appears in its arguments, output or log file.
- GIVEN `--help` or `-h`, WHEN the script runs, THEN it prints the commands, the conf file and an example, and exits 0.
- GIVEN `docs/CATALOG-HOST.md`, WHEN each `./catalog-host.sh` line in it runs with `--help` or against the test host, THEN it runs without error and every Expected text equals the real output.
- GIVEN no real host, WHEN the test script runs every command, THEN each acceptance criterion above holds.

## Constraints

- **Deadline:** none
- **Tech stack:** plain Bash in `catalog-server/`, reusing `./build.sh build --deb`; no new tool
- **Dependencies:** a host reachable by ssh and scp with a host alias from the conf file; six role ARNs (four robot buckets, two OTA3 accounts) created on the AWS side and not yet existing; the `novarc-catalog-sync` package; PostgreSQL on the instance for dev, with RDS for production decided later
- **Other:** dev host in the `novai-dev` account, production host in its own AWS account; until a host exists, only tests that need no real host run; the owner runs every live step

## Open Questions

> Must be empty (all answered) before TRD generation begins.

- [x] Success check: HOST-9
- [x] Scope: HOST-12
- [x] Constraints: HOST-13
- [x] Host access and name: HOST-4
- [x] Role ARNs: HOST-5
- [x] Production database: HOST-6

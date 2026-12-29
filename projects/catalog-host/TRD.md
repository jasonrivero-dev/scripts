# TRD: Catalog host script

**Status:** Draft (rewritten 2026-12-23 for the packaged host installer)
**Author:** SCRIPT HUB-111
**Date:** 2026-12-17
**Related PRD:** [PRD.md](PRD.md)

---

## Architecture Overview

`catalog-server/catalog-host.sh` runs on the laptop and works on one host chosen by `--env`. Every contact with the host goes through one function, `host_transport`, so an ssm transport can replace ssh and scp later without touching any other code. Nothing of this repository runs on the host: the host runs `dpkg`, the packaged `catalog-install` and `catalog-ctl`, and (step 0) the AWS vendor installer.

```
laptop                                                    host (dev: novai-dev account)
catalog-host.sh ──reads──> catalog-host.conf
      │                    (hosts, profile rows, paths, modes, AWS CLI values)
      ├─ local .deb x2  <── ./cat-ctl.sh build --deb (target/debian)
      ├─ token public key  <── api.conf STATE_DIR/PUBLIC_KEY_STATE
      └─ host_transport run|put ──ssh / scp──> apt-get (tools), AWS vendor installer, dpkg -i,
                                                /var/opt/novarc/.aws/config,
                                                /opt/novarc/catalog/catalog-install, catalog-ctl
```

Commands (PRD stories and criteria):

| Command | Changes the host | Output |
|---------|------------------|--------|
| `check` | no | one line per item: `ok ...` or `missing ...`; exit 1 when any is missing |
| `aws-cli` | yes | step 0: `already ...` or `created ...`; built and live-tested |
| `config` | yes | writes the profile file; `already ...` or `created ...` |
| `install` | yes | uploads, `dpkg -i`, profile file, `aws_profile` lines of the host sync config, `catalog-install --token-public-key PATH`; its lines and exit code |
| `start\|stop\|restart [server\|sync\|all]` | yes | the lines and exit code of `catalog-ctl` |
| `purge [--database]` | yes | `dpkg --purge` of both packages; with `--database` `catalog-install --drop-data --yes` runs first |
| `logs [server\|sync\|all] [--lines N] [--follow]` | no | the lines and exit code of `catalog-ctl logs`; built after CATALOG commits it |
| `status` | no | `catalog-ctl status` and the facts of Clarifications #26 |

Order for a new host: `aws-cli`, then `install` (writes the profiles, then runs the installer), then `status`. `config` alone rewrites the profile file.

Decided (owner; Clarifications #19 to #24):

- The packages carry everything: dependencies, accounts, database, migrations and service control are done by `catalog-install` and `catalog-ctl` (HOST-30 to HOST-34). This script copies no script to a host and installs no tool on a host except the AWS CLI in step 0 (HOST-35).
- The installer exits 11 when a profile of the sync config gives no credentials; the host needs its profile file before the installer runs.
- A2: the ssh login runs `sudo` without a password; `check` fails with `missing passwordless sudo for <user>` otherwise.
- A5: the `robot data '<key>': ... <n> failed, ...` line is confirmed against a real run (done 2026-12-23, test TEST-6).

Decided (owner, 2026-12-23, Clarifications #25): `install` writes the profile file (the `config` logic) after `dpkg -i` and before `catalog-install`, because the installer exits 11 without it.

Decided (owner, 2026-12-23, Clarifications #26): `status` runs `catalog-ctl status all` and keeps the facts it prints today that `catalog-ctl` does not report: installed version against the local `.deb`, config mode and owner, bucket readability per profile, and one sync run.

Decided (owner, 2026-12-23, Clarifications #30): `catalog-ctl logs [server|sync|all] [--lines N] [--follow]` exists in the server package (journal only, default target `all`, default 100 lines, exit 0, 1, 2, 3); `catalog-host.sh logs` passes the target and options to it and returns its exit code.

Decided (owner, 2026-12-23, Clarifications #27): `purge` keeps the data (HOST-31, PRD) and `purge --database` runs `catalog-install --drop-data --yes` before `dpkg --purge`.

Decided (owner, 2026-12-23, Clarifications #28): `check` is the existing remote check (sudo, tools, package, profile file) plus `catalog-install --check` when the installer is present; the `psql` probe of the database is dropped.

## Stack Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Language | Bash, `set -uo pipefail`, sourcing `lib/dev-log-lib` and `protected-lib.sh` | Same as the other scripts in `catalog-server/` (CLAUDE.md Structural Overrides; PRD Constraints) |
| Transport | `host_transport run ENV CMD...` and `host_transport put ENV LOCAL REMOTE`, ssh and scp with `BatchMode=yes` | One replaceable function (HOST-4, HOST-12) |
| Settings | `catalog-host.conf`, same `KEY=value` and `ROW=a\|b\|c` style as `build.conf` and `prerequisites.conf`; no value inline in the script | CLAUDE.md global rule on magic values; PRD goal 3 |
| Package source | the newest `novarc-catalog-sync_*.deb` and `novarc-catalog-server_*.deb` in `$CATALOG_REPO/$DEB_DIR`, read from `cat-ctl.conf` | Same rule as `./cat-ctl.sh install` |
| Package install | `dpkg -i` of both uploaded files on the host, then `/opt/novarc/catalog/catalog-install --token-public-key PATH` | catalog-server TRD (host-installer), Remote use; RFC-049 Decision G |
| Token public key | the file `api.conf` names (`STATE_DIR/PUBLIC_KEY_STATE`), uploaded to the host temp directory; a file whose text holds `PRIVATE KEY` stops the command before any remote call | HOST-28; the private key never reaches a host |
| AWS CLI | step 0, `aws-cli`: vendor zip, signature check against a pinned fingerprint, vendor installer | HOST-35; built in `lib/host-aws.sh` |
| Profile names | `ota3-dev`, `ota3-prod`, `swr-test`, `novai-test`, `novai-prod`, `cat-prod` | They are the `aws_profile` values of `config/catalog-sync.toml`, so the shipped config works unchanged |
| Profile body | `role_arn` from the conf row, `credential_source = Ec2InstanceMetadata`, `region` from the conf | HOST-5; RFC-049 Decision D |
| Profile file | `/var/opt/novarc/.aws/config` on the host (`HOME` of the unit, `package/novarc-catalog-sync.service` line 10), owned by `novarc`, mode 0600, directory 0700 | The sync runs as `novarc` with that `HOME` |
| Database on the host | created by `catalog-install` (roles, grants, passwords, migrations); the password never leaves the host | HOST-30 to HOST-34 |
| Tests | fake `ssh`, `scp`, `sudo`, `dpkg`, `dpkg-query`, `curl`, `gpg`, `unzip`, `apt-get`, `uname`, `aws`, `catalog-install`, `catalog-ctl`, `systemctl`, `journalctl` on a private `PATH`; remote paths from the conf are pointed at a sandbox directory | Same method as `tests/robot-mock.test.sh`; PRD last criterion |

## Data Model

None. The script keeps no state on the laptop. State on the host is the package, the database, `catalog.env`, the profile file and the timer.

### Conf file `catalog-host.conf`

```
DEFAULT_ENV=dev
# HOST=<env>|<ssh alias>|<transport>|<ssh user>|<AWS region>   alias and transport empty until a host exists
HOST=dev|catalog-dev|ssh|ubuntu|us-west-2
HOST=prod|||ec2-user|us-west-2
# PROFILE=<env>|<profile name>|<role ARN>   ARN empty until the role exists; no value is invented
PROFILE=dev|ota3-dev|            (six rows for dev, six for prod)
REMOTE_TMP_PREFIX=catalog-host
PROFILE_FILE=/var/opt/novarc/.aws/config
PROFILE_DIR_MODE=700
PROFILE_FILE_MODE=600
SERVICE_USER=novarc
SERVICE_GROUP=novarc
INSTALLED_CONFIG=/etc/novarc/catalog/catalog-sync.toml
INSTALLED_CONFIG_MODE=640
PREREQ_COMMANDS=aws
SSH_OPTIONS=-o BatchMode=yes
SSH_CONNECT_TIMEOUT_SECONDS=15
SYNC_WAIT_SECONDS=900
AWS_CLI_URL, AWS_CLI_MIN_VERSION, AWS_CLI_KEY_FINGERPRINT, AWS_CLI_KEY_FILE, AWS_CLI_TOOLS, AWS_CLI_TOOL_PACKAGES, AWS_CLI_DOWNLOAD_SECONDS   (step 0, built)
INSTALLER=/opt/novarc/catalog/catalog-install      (new: installer and manager paths on the host)
CTL=/opt/novarc/catalog/catalog-ctl
```

The ssh user, region, timeouts and prod rows are conf values, never inline; the numbers shown are starting values the owner can change. The transport is `ssh` for every row until another one exists; any other value stops with `transport <name> is not built`.

## CLI Contract

```
./catalog-host.sh [--env NAME] check | aws-cli | config | install | start | stop | restart | purge | status | logs
./catalog-host.sh [--env NAME] start|stop|restart [server|sync|all]
./catalog-host.sh [--env NAME] purge [--database]
./catalog-host.sh -h | --help
```

| Exit | Meaning |
|------|---------|
| 0 | success; for `check`, nothing missing; for `status`, every fact passed |
| 1 | a step failed, an item is missing, or a fact failed |
| 2 | wrong command or option |

`install`, `start`, `stop`, `restart` and `purge` return the exit code of the installer or `catalog-ctl` they ran (installer: 0, 1, 2, 3, 11; `catalog-ctl`: 0, 1, 2, 3), so exit 11 reaches the operator unchanged.

Failures and the empty-value message: one `[error]` line naming the conf entry, for example `config: PROFILE dev/ota3-dev has no role ARN in catalog-host.conf`; no stack trace; nothing on the host is changed when a required value is empty (the whole conf is validated before the first remote call).

## Implementation Plan

> Ordered steps. Each step is a commit boundary.

### Step 1: Conf, skeleton, transport

- **Files:** `catalog-server/catalog-host.conf`, `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** conf loader that rejects an unknown key and a malformed row; option parsing, `--help`, exit codes; `host_transport run|put`; validation of the conf per command (empty alias, empty ARN, unknown transport) before any remote call; no command bodies yet.
- **Verify:** `bash -n`; tests for `--help`, unknown option (exit 2), empty alias, empty ARN message, unknown transport, and `--env` for a row that does not exist, and `--env prod` selecting the prod host row and its six profile rows.

### Step 2: `check` and `status`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** `check` lists only what the operator prepares: passwordless sudo, the `aws` command (`PREREQ_COMMANDS=aws`), the two built `.deb` files on the laptop, the profile file; then runs `catalog-install --check` on the host and shows its lines, or prints `missing installer ...` when it is not there (Clarifications #28, #31). `status` prints package version against the local `.deb` version, the config mode and owner, one readability line per `[robot_data.*]` bucket of the installed config, timer enabled and active, then one sync run with a `robot data` line per bucket. With no `.deb` in `$CATALOG_REPO/$DEB_DIR`, it prints the installed version and a `[warn]` line `no local .deb to compare`; that is not a failure.
- **Verify:** tests with a fake host in each state: empty, installed, installed with one bucket denied, sync exit non-zero, installed with no local `.deb`.

### Step 2A: `aws-cli` (step 0; built, live-tested)

- **Files:** `catalog-server/lib/host-aws.sh`, `catalog-server/aws-cli-team.pub`, `catalog-server/catalog-host.conf`, `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** skip when `aws` is at least `AWS_CLI_MIN_VERSION`; apt-install the missing tools of `AWS_CLI_TOOLS`; download the zip and `.sig` on the host; import the uploaded key into a throwaway keyring; the primary fingerprint must equal `AWS_CLI_KEY_FINGERPRINT`; the signature must verify with it; run the vendor installer; check the version.
- **Verify:** fake-host tests: already installed, bare host, arm host, upgrade, missing tool, apt failure, wrong fingerprint, bad signature, failed download, failed installer, version too low, unreachable host.

### Step 3: `install`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/catalog-host.conf`, `catalog-server/tests/catalog-host.test.sh`
- **What:** validate everything before the first remote call (host row, six ARNs for the profile file, both `.deb` files present, the public key file present and not a private key); make a temp directory on the host with `mktemp -d`; upload both `.deb` files and the key; per package compare the installed version with the file and run `dpkg -i` when they differ (`already ...` otherwise) and verify the version; write the profile file (Step 4 logic, Clarifications #25); run `sudo catalog-install --token-public-key PATH` and print its output; return its exit code; remove the temp directory on success and on failure.
- **Verify:** tests with a fake `catalog-install`: first run `created`, second run `already`, exit 11 passes through, exit 2 passes through, a failed upload leaves no temp directory, a private key is refused before any remote call, no password, ARN or key text in any `ssh`, `scp` or `sudo` argument, and no repository script uploaded; the host runs only `mktemp`, `dpkg-query`, `dpkg`, the profile-file write and credentials check of Step 4, `catalog-install` and `rm`.

### Step 3B: `purge`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** `purge` runs `dpkg --purge` for both packages when installed (`already ...` otherwise); `purge --database` first runs `sudo catalog-install --drop-data --yes` (Clarifications #27); the order is drop first, because the installer is removed with the package.
- **Verify:** tests: purge on an installed fake host, second purge only `already`, `--database` order (drop before purge), without the flag no drop call, drop failure stops before `dpkg --purge`.

### Step 3C: `start`, `stop`, `restart`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** each runs `sudo catalog-ctl <command> <target>` (target `all` by default; any other target than `server`, `sync`, `all` exits 2 before a remote call); `status` runs `catalog-ctl status all` and then the facts of Clarifications #26.
- **Verify:** tests with a fake `catalog-ctl`: arguments passed, exit codes passed through, unknown target exits 2 with no remote call.

### Step 3D: `logs`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** runs `sudo catalog-ctl logs <target> [--lines N] [--follow]` and passes its output and exit code through; an unknown target exits 2 before a remote call. Built after CATALOG commits `catalog-ctl logs`.
- **Verify:** tests with a fake `catalog-ctl logs`: arguments passed, exit code passed through, unknown target exits 2 with no remote call.

### Step 3E: deploy hook (HOST-10)

- **Files:** `catalog-server/cat-ctl.sh`, `catalog-server/tests/cat-ctl.test.sh`
- **What:** `cat-ctl.sh deploy` runs `build --deb` then `catalog-host.sh install` for the chosen env; replaces `deploy: on hold`.
- **Verify:** test with a fake `catalog-host.sh`.

### Step 4: `config`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** builds the profile file text from the PROFILE rows and sends it on standard input to one remote command that writes a temp file, compares it with `PROFILE_FILE`, and replaces it (mode and owner from the conf) only when it differs; backup of the old file first; then checks that every profile gives credentials (`aws sts get-caller-identity` as `novarc`, `HOME=/var/opt/novarc`). Nothing is changed when any ARN is empty.
- **Verify:** tests: empty ARN stops before any remote call; first run `created`; second run `already`; a changed ARN rewrites the file and keeps a backup; file mode 0600 and directory 0700; a profile with no credentials exits 1 naming it.

### Step 4B: end-to-end test of the installer on the host

- **Files:** `catalog-server/installer-preflight.sh`, `installer-e2e.sh`, `installer-e2e.conf`, `lib/installer-e2e-common.sh`, `lib/installer-e2e-steps.sh`, `e2e.sh` (phase `installer`), `docs/INSTALLER-E2E.md`
- **What:** the owner runs the test on `catalog-dev`; it runs the catalog TRD request 2 cases through `catalog-host.sh` and direct installer calls, then purges (Clarifications #32).
- **Verify:** `bash tests/installer-e2e.test.sh` (pre-flight and refusals against a fake host); the owner's run of `./installer-e2e.sh` passes.

### Step 4C: laptop flow and removal of the replaced scripts

- **Files:** new `catalog-server/local-install.sh`, `local-test-db.sh`, `tests/local-install.test.sh`, `tests/local-test-db.test.sh`; changed `e2e.sh`, `cat-ctl.sh` (`install`), `lib/` (messages), `api-e2e.sh`, `catalog-report.sh`, `robot-seed.sh`, `robot-mock.sh`, `api-run.sh`, `api-keys.sh`, `api-token.sh`, `tests/e2e.test.sh`, `tests/cat-ctl.test.sh`, `tests/api-e2e.test.sh`, the documents that name a deleted script (`README.md`, `docs/`); deleted `setup-database.sh`, `setup-api-role.sh`, `api-setup.sh`, `api-install.sh`, `scram-verifier.py`, `tests/setup-database.test.sh` and the settings keys only they read
- **What:**
  1. `cat-ctl.sh install` installs both built packages on this machine (existing script); `local-install.sh` runs `catalog-install --token-public-key` with the public key of `api-keys.sh` (the installer stops with exit 11 until the `aws` and `config` phases have given the service user credentials); every step prints `already ...` or `created`; refuses a key file that holds a private key; returns the installer's exit code (Clarifications #33).
  2. `local-test-db.sh`: creates `catalog_test` (`DB_TEST_NAME`) owned by the role `catalog` and gives `catalog_api` CONNECT on it, as `postgres` through sudo with the SQL on standard input; `already ...` or `created` (Clarifications #34).
  3. `e2e.sh` phases in this order: `prerequisites`, `build`, `package`, `api-keys`, `laptop-packages` (`cat-ctl.sh install`), `aws`, `config`, `laptop-install` (`local-install.sh`), `test-database` (`local-test-db.sh`), `access`, `migrate`, `test-unit`, `test-integration`, `audit`, `ingest`, `robot-seed`, `api`, `trigger`, `status`, `report`, `installer`; the phases `database`, `api-role` and `install` are removed (Clarifications #38).
  4. `cat-ctl.sh install` runs `local-install.sh` and no longer calls `install-prerequisites.sh` or `setup-database.sh`.
  5. `api-e2e.sh` drops its `api-install.sh` and `api-setup.sh` steps: the package carries the server binary, its config and its unit (Clarifications #36).
  6. Messages that say "run setup-database.sh" (or another deleted script) name `./local-install.sh` instead.
  7. Keys read only by a deleted script are removed from `database.conf`, `api.conf` and `prerequisites.conf`; the list comes from a grep when the step is built and is named in the report. Keys another script reads stay (Clarifications #37).
  8. `purge-catalog.sh` stays as it is.
- **Verify:** every `tests/*.test.sh` passes; a grep of the repository finds no reference to a deleted script or removed key; the owner runs `./e2e.sh --only laptop-install,test-database` on the laptop.

### Step 4D: laptop server control and uninstall

- **Files:** new `catalog-server/lib/local-service.sh`; changed `cat-ctl.sh`, `local-test-db.sh` (`--drop`), `lib/common.sh`, `lib/host-service.sh`, `tests/cat-ctl.test.sh`, `tests/local-test-db.test.sh`, `tests/catalog-host.test.sh`; new `guides/TEST-LAPTOP-CATALOG.md` (the only test guide) and `docs/CATALOG-HOST-ROLES.md`, replacing `docs/INSTALLER-TEST.md`
- **What:** `start|stop|restart|status|logs server|all` run the packaged `catalog-ctl` with sudo and return its exit code; `purge` removes both packages, `purge --database` first drops `catalog_test`, then runs `catalog-install --drop-data --yes`. On laptop and host, `purge --database` without the installer exits 1 while `DB.secrets` exists (Clarifications #40).
- **Verify:** the fake tests; the owner runs `guides/TEST-LAPTOP-CATALOG.md`.

### Step 5: Documents

- **Files:** `catalog-server/docs/CATALOG-HOST.md`, `catalog-server/README.md`
- **What:** (PRD story: scenario document) scenario document with a table per scenario (columns Step, Who, Status, Command, Expected, If it differs), written as the spec of the script; every Expected string copied from the test output; README row. `./cat-ctl.sh deploy` follows Step 3E.
- **Verify:** every `./catalog-host.sh` line in the document runs `--help` and the fake-host tests without error; grep of the repository for references to renamed headings.

### Step 6: Owner live test

- **Files:** none
- **What:** the owner runs `CATALOG-HOST.md` on a real host after it and the six role ARNs exist. Until then only Steps 1 to 5 are done and the PRD criteria hold against the fake host.
- **Verify:** the PRD acceptance criteria on a real host, including the `robot data '<key>'` line format of `status` (A5); output pasted into the tracker item for the host.

## Test Plan

### Unit Tests

| Test | File | PRD Criterion |
|------|------|---------------|
| install on an empty fake host prints only `created`, exit 0 | `tests/catalog-host.test.sh` | install creates |
| second install prints only `already`, host state unchanged | `tests/catalog-host.test.sh` | install again |
| `check` on an empty host lists each missing item (profile file, installer), changes nothing, exit 1; with the installer present it runs `catalog-install --check` and takes its exit code; no package, database, env file or timer line | `tests/catalog-host.test.sh` | check |
| `status` on an installed host reports version, config mode, scheduled timer, one `robot data` line per bucket | `tests/catalog-host.test.sh` | status |
| `status` with a denied bucket or failed sync exits 1 | `tests/catalog-host.test.sh` | status |
| `status` with no local `.deb` warns and does not fail | `tests/catalog-host.test.sh` | status |
| empty ARN, empty alias, unknown transport stop before any remote call with a one-line message naming the entry | `tests/catalog-host.test.sh` | empty value |
| a planted password marker appears in no argument of any fake `ssh`, `scp` or `sudo` call, no output line and no log line | `tests/catalog-host.test.sh` | no secret |
| `--help` and `-h` print commands, conf file and example, exit 0 | `tests/catalog-host.test.sh` | help |
| `install` uploads both packages and the key, runs `dpkg -i`, writes the profile file, adds the `aws_profile` lines to the host sync config, runs `catalog-install --token-public-key`, passes its exit code (0, 1, 2, 3, 11) | `tests/catalog-host.test.sh` | install, exit 11 |
| `install` adds the 9 `aws_profile` lines (mapping of the repository config, backup, mode 640), a second run prints `already`, a differing profile is kept with a warning, a profile that is no `PROFILE` row or a missing repository config stops before any remote call | `tests/catalog-host.test.sh` | sync config |
| `aws-cli` installs after the signature check, refuses a wrong fingerprint or bad signature, prints `already ...` the second time | `tests/catalog-host.test.sh` | step 0 |
| `purge` keeps the data; `purge --database` drops first; second purge only `already` | `tests/catalog-host.test.sh` | purge |
| `start`, `stop`, `restart` pass the target to `catalog-ctl`; an unknown target exits 2 | `tests/catalog-host.test.sh` | start/stop/restart |
| for `install`, `start`, `stop`, `restart` and `purge` no host command except `dpkg`, `catalog-install`, `catalog-ctl` (and `dpkg-query`, `mktemp`, `rm`, `uname`) appears in the fake `ssh` log; no repository script is ever uploaded | `tests/catalog-host.test.sh` | no repository script on the host |
| laptop: server start, stop, restart, status, logs; `purge` keeps the data, `purge --database` removes it, second run `already removed` | Step 4D | `tests/cat-ctl.test.sh`, `tests/local-test-db.test.sh`; owner run of `guides/TEST-LAPTOP-CATALOG.md` |
| `cat-ctl.sh deploy` builds and calls `catalog-host.sh install` | `tests/cat-ctl.test.sh` | deploy |
| `config` with valid ARNs writes the profile file, checks credentials, second run `already` | `tests/catalog-host.test.sh` | config success |
| `logs` passes target and options to `catalog-ctl logs` and its exit code; unknown target exits 2 with no remote call | `tests/catalog-host.test.sh` | logs |
| every `./catalog-host.sh` line of `docs/CATALOG-HOST.md` runs with `--help` or against the fake host; Expected text equals the output | `tests/catalog-host.test.sh` | document check |
| `--env prod` uses only the prod host row and prod profile rows | `tests/catalog-host.test.sh` | prod rows |
| `installer-preflight.sh` reports each missing item and changes nothing; `installer-e2e.sh` refuses an env outside `ALLOWED_ENVS` and stops after a failed pre-flight with no change | `tests/installer-e2e.test.sh` | installer phase |
| `e2e.sh` lists the `installer` phase, skips it in a full run and runs it with `--only installer` | `tests/e2e.test.sh` | installer phase |
| `local-install.sh` first run `created`, second `already`, private key refused, installer exit code returned | `tests/local-install.test.sh` | laptop flow |
| `local-test-db.sh` creates `catalog_test` and the CONNECT grant, second run `already` | `tests/local-test-db.test.sh` | laptop flow |
| no file of `catalog-server/` names a deleted script or a removed key | `tests/e2e.test.sh` | replaced scripts removed |
| every criterion above runs with no real host | `tests/catalog-host.test.sh` | no real host |

### Integration Tests

| Scenario | Tool | PRD Criterion |
|----------|------|---------------|
| aws-cli, install, status on a real host, twice | owner, `docs/CATALOG-HOST.md` | install twice, status |
| the installer phase on the catalog host, then the deletion of the replaced scripts | owner, `e2e.sh installer`; then `bash tests/*.test.sh` | e2e phase and cleanup |
| a robot bucket whose role ARN is wrong shows as not readable in `status` | owner | status |

## Security

- No AWS key exists in any file: the host reads buckets through its instance role and `role_arn` profiles (`credential_source = Ec2InstanceMetadata`). Role ARNs are not secrets; they still travel on standard input, not in a command line, and are not printed.
- The database passwords are created and stored by `catalog-install` on the host (`/etc/novarc/catalog/`). The laptop never reads them. The test plants a marker value as the password and proves it is in no argument, output or log.
- Only the public half of the token key is uploaded (HOST-28); a file that holds `PRIVATE KEY` is refused before any remote call.
- Step 0 checks the AWS CLI download against a pinned key fingerprint before it runs anything from the zip.
- The script never reads `.env` files or secret files on the laptop.
- Profile file is 0600 in a 0700 directory, owned by `novarc`; temp directories on the host are made with `mktemp -d` (0700) and removed on exit and on failure.
- The `.deb` and key uploads carry no secret.
- No new environment variables, so `.env.example` is unchanged.
- Dev and production hosts are separate rows; `--env` is required to name production explicitly, the default row is dev.

## Rollout

- [ ] Steps 1 to 5 reviewed and the fake-host tests pass: `bash tests/catalog-host.test.sh`
- [ ] `catalog-ctl logs` exists before Step 3D starts
- [ ] Owner supplies host alias, ssh user and the six role ARNs as conf values
- [ ] Owner runs `docs/CATALOG-HOST.md` on the dev host
- [ ] Step 4C: the deleted scripts stay in git history; rollback is `git restore` of the named files
- [ ] Rollback: `./catalog-host.sh purge --database` removes the packages and the data; the profile file and the AWS CLI stay (the profile file has a backup next to it).

## Clarifications

> Answers to UNBACKED assumptions raised during /implement. Each row backs later steps and
> sessions as `TRD: Clarifications #<n>`. Never record secret values here.

| # | Step | Question | Answer | Source | Date |
|---|------|----------|--------|--------|------|
| 1 | Step 3 | How does a host without the repository apply the migrations? | `catalog-install` runs `catalog-server migrate` from the package (HOST-31) | user (HOST-31) | 2026-12-23 |
| 2 | Step 2 | Does the ssh login have passwordless sudo? | Yes; `check` fails with a one-line message otherwise | user (HOST-16) | 2026-12-17 |
| 3 | Step 2 | Who installs PostgreSQL, python3, psql on the host? | `catalog-install` phase P2; `check` reports missing ones | user (HOST-31) | 2026-12-23 |
| 4 | Step 3 | May `install` start the timer? | Yes, `systemctl enable --now` | user (HOST-16) | 2026-12-17 |
| 5 | Step 2 | Is the `robot data` line format confirmed? | Confirmed against a real run on 2026-12-23 (TEST-6) | user (HOST-16) | 2026-12-17 |
| 6 | Step 1 | What exit code does an unknown `--env` name give? | 2, as a wrong option value | user (HOST-25) | 2026-12-17 |
| 7 | Step 1 | Does `catalog-host.sh` source `protected-lib.sh`? | No; nothing in the laptop script uses it | user (HOST-25) | 2026-12-17 |
| 8 | Step 1 | How do tests call `host_transport`? | `main` runs only when the script is executed, so tests can source it | user (HOST-25) | 2026-12-17 |
| 9 | Step 1 | What does a command with no body do? | Prints `<cmd>: not built yet` and exits 1 | user (HOST-25) | 2026-12-17 |
| 10 | Step 2 | Where does the host prerequisite list live? | Conf key `PREREQ_COMMANDS` | user (HOST-26) | 2026-12-17 |
| 11 | Step 2 | How are multi-line remote scripts sent? | On standard input to `bash -s` through `host_transport run` | user (HOST-26) | 2026-12-17 |
| 12 | Step 2 | How is a bucket tested as readable? | The service user lists one object with its profile: `aws s3api list-objects-v2 --max-items 1 --profile P --region R` with `AWS_CONFIG_FILE` set | user (HOST-26) | 2026-12-17 |
| 13 | Step 2 | How is the sync run read? | Journal since a timestamp taken before `systemctl start --wait`; a bucket passes when its `robot data` line shows `0 failed` | user (HOST-26) | 2026-12-17 |
| 14 | Step 3 | The host has no PostgreSQL or AWS CLI. Who installs them? | PostgreSQL, `openssl`, `python3` by `catalog-install`; the AWS CLI by step 0 (HOST-35); no script of this repository runs on a host | user, 2026-12-23 | 2026-12-23 |
| 15 | Step 3 | Does `install` include the server package? | Yes (PROC-4) | user (PROC-4) | 2026-12-22 |
| 16 | Step 3 | How does the host get the token public key? | `catalog-install --token-public-key PATH`; the file is the public key named by `api.conf`; no private key on a host (HOST-28) | user (HOST-28, HOST-31) | 2026-12-23 |
| 17 | Step 3 | Which account runs the services? | `novarc`; `install` and `status` check unit `User` and process owner | user, 2026-12-23 | 2026-12-23 |
| 18 | Steps 3B to 3E | Scope: purge, start/stop/restart, logs, deploy hook, in the order install, purge, start/stop/restart, logs, deploy, config | Yes | user, 2026-12-23 | 2026-12-23 |
| 19 | Step 2A | Who installs the AWS CLI on a host? | Step 0 of `catalog-host.sh` (`aws-cli`), not the installer | user (HOST-35) | 2026-12-23 |
| 20 | Step 2A | Which key is pinned and how is the key supplied? | Fingerprint `FB5DB77FD5C118B80511ADA8A6310ACC4672475C`, checked against the AWS page; key in the repository, uploaded to a throwaway keyring | user, 2026-12-23 | 2026-12-23 |
| 21 | Step 2A | Which tools does step 0 install? | `curl`, `gnupg`, `unzip` with `apt-get` when missing | user, 2026-12-23 | 2026-12-23 |
| 22 | Step 4 | Where do the profiles and the credentials check go? | `config`, not step 0; they wait for the six role ARNs | user, 2026-12-23 | 2026-12-23 |
| 23 | Step 3 | Where do the installer and the manager live, and who runs them? | Server package `/opt/novarc/catalog/catalog-install` and `catalog-ctl`; `catalog-host.sh` runs them over `ssh` and `sudo` (HOST-32) | user (HOST-32) | 2026-12-23 |
| 24 | Step 3 | Does the installer keep data and passwords on re-run and purge? | Yes; `--reset-passwords` and `--drop-data --yes` only on request (HOST-31, HOST-34) | user (HOST-34) | 2026-12-23 |
| 25 | Step 3 | Does `install` write the profile file between `dpkg -i` and the installer? | Yes | user, 2026-12-23 (recommended) | 2026-12-23 |
| 26 | Step 3C | Does `status` keep its extra facts next to `catalog-ctl status`? | Yes | user, 2026-12-23 (recommended) | 2026-12-23 |
| 27 | Step 3B | Does `purge` keep the data? | Yes; `purge --database` drops it first | user, 2026-12-23 (recommended) | 2026-12-23 |
| 28 | Step 2 | What is `check` after the rewrite? | Existing facts plus `catalog-install --check`; no `psql` probe | user, 2026-12-23 (recommended) | 2026-12-23 |
| 29 | Step 3D | Who answers the `logs` questions? | CATALOG (a `catalog-ctl logs` command and the log place) | user, 2026-12-23 | 2026-12-23 |
| 30 | Step 3D | Does `catalog-ctl logs` exist, and how does `logs` use it? | Yes (journal only, default target `all`, default 100 lines); `catalog-host.sh logs [server\|sync\|all] [--lines N] [--follow]` passes through | user, 2026-12-23 | 2026-12-23 |
| 31 | Step 2 | Which items does `check` keep? | Only what the operator prepares: sudo, the AWS CLI, the two `.deb` files, the profile file; `catalog-install --check` covers the rest | user, 2026-12-23 ("Trim it") | 2026-12-23 |
| 32 | Step 4B | How does the host test run and what does it wipe? | On `catalog-dev` over ssh, after a pre-flight script; it wipes the catalog data and both packages; `ALLOWED_ENVS=dev`; in `e2e.sh` it runs only with `--only installer`; the refused private-key case uploads a header-only text file; `--follow` accepts exit 0, 124 or 130 | user (host, scripts split, delete old scripts), 2026-12-23; the last three details taken as-is | 2026-12-23 |
| 33 | Step 4C | How does the laptop install the packages? | New `local-install.sh`: `dpkg -i` of both packages, then `catalog-install` with the test public key | user, 2026-12-23 ("yes, apply all fixes") | 2026-12-23 |
| 34 | Step 4C | Where does `catalog_test` come from? | New small `local-test-db.sh` with its own `already`/`created` output | user, 2026-12-23 ("yes, apply all fixes") | 2026-12-23 |
| 35 | Step 4C | What order does the laptop `e2e.sh` use? | Superseded by #38 | user, 2026-12-23 ("yes, apply all fixes") | 2026-12-23 |
| 36 | Step 4C | What happens to the API setup scripts? | `api-setup.sh` and `api-install.sh` are deleted (the package carries binary, config and unit); `api-keys.sh`, `api-token.sh`, `api-client.sh`, `api-run.sh` stay | user, 2026-12-23 ("yes, apply all fixes") | 2026-12-23 |
| 37 | Step 4C | Which settings keys go? | Only keys read by no remaining script, found by grep when built and named in the report | user, 2026-12-23 ("yes, apply all fixes") | 2026-12-23 |
| 38 | Step 4C | What order does the laptop `e2e.sh` use, given that the installer checks AWS credentials before it creates the database? | prerequisites, build, package, api-keys, laptop-packages, aws, config, laptop-install, test-database, access, migrate, tests, then the rest; phases database, api-role, install removed; `local-install.sh` takes the words `packages` and `installer`; the installer is not changed | user, 2026-12-23 ("I agree") | 2026-12-23 |
| 39 | Step 3 | Who adds the `aws_profile` lines to the host's `catalog-sync.toml`, which the package ships without them? | `catalog-host.sh install`, between `write_profile_file` and the installer, with the mapping of `$CATALOG_REPO/$SYNC_CONFIG` (`sync-profiles.awk`), backup first, other lines untouched, a profile that differs kept with a warning; the packaged file stays unchanged. Every profile of the mapping must be a `PROFILE` row of the env (checked before any remote call) | user, 2026-12-24 ("Yes, build it", relayed by COORDINATOR HUB-111) | 2026-12-24 |
| 40 | Step 4D | How are the server controlled and the software removed on the laptop? | `cat-ctl.sh` takes the host's words: `start`, `stop`, `restart`, `status`, `logs` with `server` or `all`, and `purge [--database]`; no script is renamed; without a target the sync commands stay as they were | user, 2026-12-24 ("yes, build the two laptop tools first", relayed by COORDINATOR HUB-111) | 2026-12-24 |

## Traceability Matrix

| PRD Acceptance Criterion | TRD Step | Test |
|--------------------------|----------|------|
| no AWS CLI: `aws-cli` verifies the signature, installs, second run `already` | Step 2A | `aws-cli` tests |
| no package, `install` prints `created ...`, exit 0 | Step 3 | install on an empty fake host |
| profiles without credentials: `install` returns exit 11, database untouched | Steps 3 and 4 | exit 11 test |
| same host, `install` again prints `already ...`, nothing changes | Step 3 | second install |
| no package, `check` lists missing items, changes nothing, exits non-zero | Step 2 | `check` on an empty host |
| installed host, `status` shows version, config mode and owner, scheduled sync, one run with data per bucket | Step 2 | `status` tests |
| valid ARNs: `config` writes the profile file, every profile gives credentials, second run `already` | Step 4 | `config` tests |
| empty role ARN, `config` stops before any change with a one-line message | Steps 1 and 4 | empty ARN tests |
| no AWS key, token or database password in arguments, output or log | Steps 3 and 4 | no-secret test |
| package, no database: `install` leaves the database ready and a sync run stores data | Step 3 | database step test |
| each `./catalog-host.sh` line in the document runs and every Expected text equals the real output | Step 5 | document check |
| conf file with dev and prod rows: `--env prod check` uses only the prod rows | Step 1 | prod rows test |
| `--help` / `-h` prints commands, conf file, example, exits 0 | Step 1 | help test |
| install: both packages, server answers 401 without token, units run as `novarc` | Step 3 | install tests; owner live test |
| purge removes both packages; second purge only `already`; data kept unless `--database` | Step 3B | purge tests |
| stop and start change the state of both units; `restart server` touches only the server | Step 3C | start/stop/restart tests |
| logs prints the latest lines of the services, `--lines N`, exit code of `catalog-ctl logs` | Step 3D | logs tests |
| no repository script on the host, no tool installed except the AWS CLI | Steps 2A, 3 | upload and host-command tests |
| `./e2e.sh --only installer` passes on the catalog host | Step 4B | owner run; `tests/installer-e2e.test.sh` |
| `local-install.sh` runs the installer (`--check` reports), `local-test-db.sh` creates `catalog_test`; second run `already` | Step 4C | `tests/local-install.test.sh`, `tests/local-test-db.test.sh`; owner run |
| replaced scripts removed, test scripts still pass, no reference left | Step 4C | `bash tests/*.test.sh`; reference grep in `tests/e2e.test.sh` |
| laptop: server start, stop, restart, status, logs; `purge` keeps the data, `purge --database` removes it, second run `already removed` | Step 4D | `tests/cat-ctl.test.sh`, `tests/local-test-db.test.sh`; owner run of `guides/TEST-LAPTOP-CATALOG.md` |
| `cat-ctl.sh deploy` builds and calls `install` | Step 3E | deploy test |
| no real host, every criterion holds in the test script | Steps 1 to 4, 3B to 3E | whole test file |

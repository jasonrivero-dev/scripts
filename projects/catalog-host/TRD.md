# TRD: Catalog host script

**Status:** Draft
**Author:** SCRIPT HUB-111
**Date:** 2026-12-17
**Related PRD:** [PRD.md](PRD.md)

---

## Architecture Overview

`catalog-server/catalog-host.sh` runs on the laptop and works on one host chosen by `--env`. Every contact with the host goes through one function, `host_transport`, so an ssm transport can replace ssh and scp later without touching any other code.

```
laptop                                                   host (dev: novai-dev account)
catalog-host.sh ──reads──> catalog-host.conf
      │                    (hosts, 7 profile rows, paths, modes)
      ├─ local .deb  <── ./build.sh build --deb (target/debian)
      └─ host_transport run|put ──ssh / scp──> dpkg, systemctl, setup-database.sh,
                                                /var/opt/novarc/.aws/config,
                                                /etc/novarc/catalog/catalog-sync.toml
```

Commands (PRD stories and criteria):

| Command | Changes the host | Output |
|---------|------------------|--------|
| `check` | no | one line per item: `ok ...` or `missing ...`; exit 1 when any is missing |
| `install` | yes | per step `already ...` or `created ...` |
| `config` | yes | per step `already ...` or `created ...` |
| `status` | no, except one sync run | one line per fact; exit 1 when any fact fails |

`install` runs: package, database, timer. `config` runs: profile file. `status` reads the facts and runs the sync once. Order for a new host: `install`, then `config`, then `status`.

Decided in HOST-16 (recorded as Clarifications #1 to #5):

- A1: `install` copies the migration files from the laptop checkout (`CATALOG_REPO`) to the host temp directory and applies them with `psql`, one file at a time in name order.
- A2: the ssh login runs `sudo` without a password; `check` fails with `missing passwordless sudo for <user>` otherwise.
- A3: the host already has PostgreSQL, the AWS CLI v2, `python3` and `psql`; `check` reports each missing one and the script installs none.
- A4: `install` runs `systemctl enable --now` on the timer.
- A5: the `robot data '<key>': ... F <n>, ...` line (BUILD.md line 343) is confirmed against a real run before `status` is final.

## Stack Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Language | Bash, `set -uo pipefail`, sourcing `lib/dev-log-lib` and `protected-lib.sh` | Same as the other scripts in `catalog-server/` (CLAUDE.md Structural Overrides; PRD Constraints) |
| Transport | `host_transport run ENV CMD...` and `host_transport put ENV LOCAL REMOTE`, ssh and scp with `BatchMode=yes` | One replaceable function (HOST-4, HOST-12) |
| Settings | `catalog-host.conf`, same `KEY=value` and `ROW=a\|b\|c` style as `build.conf` and `prerequisites.conf`; no value inline in the script | CLAUDE.md global rule on magic values; PRD goal 3 |
| Package source | newest `*.deb` in `$CATALOG_REPO/$DEB_DIR`, read from `build.conf` | Same rule as `./build.sh install` (`build.sh:429`) |
| Package install | `dpkg -i` of the uploaded file on the host | RFC-049 Decision G |
| Profile names | `ota3-dev`, `ota3-prod`, `swr-test`, `swr-staging`, `novai-test`, `novai-prod`, `cat-prod` | They are the `aws_profile` values of `config/catalog-sync.toml` (lines 41 to 97), so the shipped config works unchanged |
| Profile body | `role_arn` from the conf row, `credential_source = Ec2InstanceMetadata`, `region` from the conf | HOST-5; RFC-049 Decision D |
| Profile file | `/var/opt/novarc/.aws/config` on the host (`HOME` of the unit, `package/novarc-catalog-sync.service` line 10), owned by `novarc`, mode 0600, directory 0700 | The sync runs as `novarc` with that `HOME` |
| Database on the host | `setup-database.sh`, `database.conf`, `protected-lib.sh`, `scram-verifier.py` and `lib/dev-log-lib` copied to a temp directory on the host and run there | HOST-11; reuses the idempotent script, so the password never leaves the host |
| Tests | fake `ssh`, `scp`, `sudo`, `dpkg-query`, `dpkg`, `systemctl`, `journalctl` on a private `PATH`; remote paths from the conf are pointed at a sandbox directory | Same method as `tests/robot-mock.test.sh`; PRD last criterion |

## Data Model

None. The script keeps no state on the laptop. State on the host is the package, the database, `catalog.env`, the profile file and the timer.

### Conf file `catalog-host.conf`

```
DEFAULT_ENV=dev
# HOST=<env>|<ssh alias>|<transport>|<ssh user>|<AWS region>   alias and transport empty until a host exists
HOST=dev|||ec2-user|us-west-2
HOST=prod|||ec2-user|us-west-2
# PROFILE=<env>|<profile name>|<role ARN>   ARN empty until the role exists; no value is invented
PROFILE=dev|ota3-dev|
PROFILE=dev|ota3-prod|
PROFILE=dev|swr-test|
PROFILE=dev|swr-staging|
PROFILE=dev|novai-test|
PROFILE=dev|novai-prod|
PROFILE=dev|cat-prod|
PROFILE=prod|ota3-dev|
PROFILE=prod|ota3-prod|
PROFILE=prod|swr-test|
PROFILE=prod|swr-staging|
PROFILE=prod|novai-test|
PROFILE=prod|novai-prod|
PROFILE=prod|cat-prod|
REMOTE_TMP_PREFIX=catalog-host
PROFILE_FILE=/var/opt/novarc/.aws/config
PROFILE_DIR_MODE=700
PROFILE_FILE_MODE=600
SERVICE_USER=novarc
SERVICE_GROUP=novarc
INSTALLED_CONFIG=/etc/novarc/catalog/catalog-sync.toml
INSTALLED_CONFIG_MODE=640
SSH_OPTIONS=-o BatchMode=yes
SSH_CONNECT_TIMEOUT_SECONDS=15
SYNC_WAIT_SECONDS=900
```

The ssh user, region, timeouts and prod rows are conf values, never inline; the numbers shown are starting values the owner can change. The transport is `ssh` for every row until another one exists; any other value stops with `transport <name> is not built`.

## CLI Contract

```
./catalog-host.sh [--env NAME] check | install | config | status
./catalog-host.sh -h | --help
```

| Exit | Meaning |
|------|---------|
| 0 | success; for `check`, nothing missing; for `status`, every fact passed |
| 1 | a step failed, an item is missing, or a fact failed |
| 2 | wrong command or option |

Failures and the empty-value message: one `[error]` line naming the conf entry, for example `config: PROFILE dev/ota3-dev has no role ARN in catalog-host.conf`; no stack trace; nothing on the host is changed when a required value is empty (the whole conf is validated before the first remote call).

## Implementation Plan

> Ordered steps. Each step is a commit boundary.

### Step 1: Conf, skeleton, transport

- **Files:** `catalog-server/catalog-host.conf`, `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** conf loader that rejects an unknown key and a malformed row; option parsing, `--help`, exit codes; `host_transport run|put`; validation of the conf per command (empty alias, empty ARN, unknown transport) before any remote call; no command bodies yet.
- **Verify:** `bash -n`; tests for `--help`, unknown option (exit 2), empty alias, empty ARN message, unknown transport, and `--env` for a row that does not exist, and `--env prod` selecting the prod host row and its seven profile rows.

### Step 2: `check` and `status`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** `check` lists package, database, `catalog.env`, profile file, timer, and the host prerequisites of A3. `status` prints package version against the local `.deb` version, the config mode and owner, one readability line per `[robot_data.*]` bucket of the installed config, timer enabled and active, then one sync run with a `robot data` line per bucket. With no `.deb` in `$CATALOG_REPO/$DEB_DIR`, it prints the installed version and a `[warn]` line `no local .deb to compare`; that is not a failure.
- **Verify:** tests with a fake host in each state: empty, installed, installed with one bucket denied, sync exit non-zero, installed with no local `.deb`.

### Step 3: `install`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** (PRD story: ready database) package step (upload with `put` to a temp directory made on the host, compare version, `dpkg -i`, verify the version, remove the temp directory); database step (copy of the host-side files, run `setup-database.sh`, apply migrations per A1); timer step (`enable --now`, A4). Every step prints `already ...` or `created ...` and verifies its result.
- **Verify:** tests: first run prints only `created`, second prints only `already`, a failed upload stops with exit 1 and leaves no temp directory, the host sees no password or ARN in any argument.

### Step 4: `config`

- **Files:** `catalog-server/catalog-host.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** builds the profile file text from the PROFILE rows and sends it on standard input to one remote command that writes a temp file, compares it with `PROFILE_FILE`, and replaces it (mode and owner from the conf) only when it differs; backup of the old file first. Nothing is changed when any ARN is empty.
- **Verify:** tests: empty ARN stops before any remote call; first run `created`; second run `already`; a changed ARN rewrites the file and keeps a backup; file mode 0600 and directory 0700.

### Step 5: Documents

- **Files:** `catalog-server/docs/CATALOG-HOST.md`, `catalog-server/README.md`
- **What:** (PRD story: scenario document) scenario document with a table per scenario (columns Step, Who, Status, Command, Expected, If it differs), written as the spec of the script; every Expected string copied from the test output; README row. `./build.sh deploy` (prints `deploy: on hold`) stays as it is until the owner decides HOST-10.
- **Verify:** every `./catalog-host.sh` line in the document runs `--help` and the fake-host tests without error; grep of the repository for references to renamed headings.

### Step 6: Owner live test

- **Files:** none
- **What:** the owner runs `CATALOG-HOST.md` on a real host after it and the seven role ARNs exist. Until then only Steps 1 to 5 are done and the PRD criteria hold against the fake host.
- **Verify:** the PRD acceptance criteria on a real host, including the `robot data '<key>'` line format of `status` (A5); output pasted into the tracker item for the host.

## Test Plan

### Unit Tests

| Test | File | PRD Criterion |
|------|------|---------------|
| install on an empty fake host prints only `created`, exit 0 | `tests/catalog-host.test.sh` | install creates |
| second install prints only `already`, host state unchanged | `tests/catalog-host.test.sh` | install again |
| `check` on an empty host lists each missing item, changes nothing, exit 1 | `tests/catalog-host.test.sh` | check |
| `status` on an installed host reports version, config mode, scheduled timer, one `robot data` line per bucket | `tests/catalog-host.test.sh` | status |
| `status` with a denied bucket or failed sync exits 1 | `tests/catalog-host.test.sh` | status |
| `status` with no local `.deb` warns and does not fail | `tests/catalog-host.test.sh` | status |
| empty ARN, empty alias, unknown transport stop before any remote call with a one-line message naming the entry | `tests/catalog-host.test.sh` | empty value |
| a planted password marker appears in no argument of any fake `ssh`, `scp` or `sudo` call, no output line and no log line | `tests/catalog-host.test.sh` | no secret |
| `--help` and `-h` print commands, conf file and example, exit 0 | `tests/catalog-host.test.sh` | help |
| `install` on a host with no database creates it, writes `catalog.env`, a run can store data | `tests/catalog-host.test.sh` | ready database |
| `--env prod` uses only the prod host row and prod profile rows | `tests/catalog-host.test.sh` | prod rows |
| every criterion above runs with no real host | `tests/catalog-host.test.sh` | no real host |

### Integration Tests

| Scenario | Tool | PRD Criterion |
|----------|------|---------------|
| install, config, status on a real host, twice | owner, `docs/CATALOG-HOST.md` | install twice, status |
| a robot bucket whose role ARN is wrong shows as not readable in `status` | owner | status |

## Security

- No AWS key exists in any file: the host reads buckets through its instance role and `role_arn` profiles (`credential_source = Ec2InstanceMetadata`). Role ARNs are not secrets; they still travel on standard input, not in a command line, and are not printed.
- The database password is created and stored by `setup-database.sh` on the host (`/etc/novarc/catalog/`, root:novarc, mode 0640, as in `setup-database.sh`). The laptop never reads it. The test plants a marker value as the password and proves it is in no argument, output or log.
- The script never reads `.env` files or secret files on the laptop.
- Profile file is 0600 in a 0700 directory, owned by `novarc`; temp directories on the host are made with `mktemp -d` (0700) and removed on exit and on failure.
- The `.deb` upload carries no secret.
- No new environment variables, so `.env.example` is unchanged.
- Dev and production hosts are separate rows; `--env` is required to name production explicitly, the default row is dev.

## Rollout

- [ ] Steps 1 to 5 reviewed and the fake-host tests pass: `bash tests/catalog-host.test.sh`
- [ ] Owner supplies host alias, ssh user and the seven role ARNs as conf values
- [ ] Owner runs `docs/CATALOG-HOST.md` on the dev host
- [ ] Rollback: nothing the script does is removed by it. To undo on the host: `sudo apt-get remove novarc-catalog-sync`, delete `PROFILE_FILE` (a backup sits next to it), `systemctl disable --now novarc-catalog-sync.timer`. These go into `docs/CATALOG-HOST.md` as their own section in Step 5.

## Clarifications

> Answers to UNBACKED assumptions raised during /implement. Each row backs later steps and
> sessions as `TRD: Clarifications #<n>`. Never record secret values here.

| # | Step | Question | Answer | Source | Date |
|---|------|----------|--------|--------|------|
| 1 | Step 3 | How does a host without the repository apply the migrations? | Copy `migrations/` from the laptop checkout and apply with `psql` in name order | user (HOST-16) | 2026-12-17 |
| 2 | Step 2 | Does the ssh login have passwordless sudo? | Yes; `check` fails with a one-line message otherwise | user (HOST-16) | 2026-12-17 |
| 3 | Step 2 | Who installs PostgreSQL, AWS CLI, python3, psql on the host? | The host already has them; `check` reports missing ones | user (HOST-16) | 2026-12-17 |
| 4 | Step 3 | May `install` start the timer? | Yes, `systemctl enable --now` | user (HOST-16) | 2026-12-17 |
| 5 | Step 2 | Is the `robot data` line format confirmed? | The line format is checked against a real run in Step 6 before `status` is declared final | user (HOST-16) | 2026-12-17 |
| 6 | Step 1 | What exit code does an unknown `--env` name give? | 2, as a wrong option value | user (HOST-25) | 2026-12-17 |
| 7 | Step 1 | Does `catalog-host.sh` source `protected-lib.sh`? | No; nothing in the laptop script uses it | user (HOST-25) | 2026-12-17 |
| 8 | Step 1 | How do tests call `host_transport`? | `main` runs only when the script is executed, so tests can source it | user (HOST-25) | 2026-12-17 |
| 9 | Step 1 | What does a command with no body do? | Prints `<cmd>: not built yet` and exits 1 | user (HOST-25) | 2026-12-17 |
| 10 | Step 2 | Where does the host prerequisite list live? | Conf key `PREREQ_COMMANDS` | user (HOST-26) | 2026-12-17 |
| 11 | Step 2 | How are multi-line remote scripts sent? | On standard input to `bash -s` through `host_transport run` | user (HOST-26) | 2026-12-17 |
| 12 | Step 2 | How is a bucket tested as readable? | The service user lists one object with its profile: `aws s3api list-objects-v2 --max-items 1 --profile P --region R` with `AWS_CONFIG_FILE` set | user (HOST-26) | 2026-12-17 |
| 13 | Step 2 | How is the sync run read? | Journal since a timestamp taken before `systemctl start --wait`; a bucket passes when its `robot data` line shows `0 failed` | user (HOST-26) | 2026-12-17 |

## Traceability Matrix

| PRD Acceptance Criterion | TRD Step | Test |
|--------------------------|----------|------|
| no package, `install` prints `created ...`, exit 0 | Step 3 | install on an empty fake host |
| same host, `install` again prints `already ...`, nothing changes | Step 3 | second install |
| no package, `check` lists missing items, changes nothing, exits non-zero | Step 2 | `check` on an empty host |
| installed host, `status` shows version, config mode and owner, scheduled sync, one run with data per bucket | Step 2 | `status` tests |
| empty role ARN, `config` stops before any change with a one-line message | Steps 1 and 4 | empty ARN tests |
| no AWS key, token or database password in arguments, output or log | Steps 3 and 4 | no-secret test |
| package, no database: `install` leaves the database ready and a sync run stores data | Step 3 | database step test |
| each `./catalog-host.sh` line in the document runs and every Expected text equals the real output | Step 5 | document check |
| conf file with dev and prod rows: `--env prod check` uses only the prod rows | Step 1 | prod rows test |
| `--help` / `-h` prints commands, conf file, example, exits 0 | Step 1 | help test |
| no real host, every criterion holds in the test script | Steps 1 to 4 | whole test file |

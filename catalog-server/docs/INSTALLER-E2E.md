# `installer-e2e.sh`: test the packaged installer on the catalog host

`installer-e2e.sh` runs the installer that ships in the server package (`catalog-install`) through its cases on the catalog host over ssh, then removes the catalog from that host. `installer-preflight.sh` checks first that the test can start. Settings: `installer-e2e.conf`; the host, units and key paths come from `catalog-host.conf`, `cat-ctl.conf` and `api.conf`. Usage: `./installer-e2e.sh --help`.

**It wipes the catalog data and both packages on the host.** It only accepts the environments in `ALLOWED_ENVS` (`dev`). The same test runs inside `./e2e.sh` as phase `installer`, but only when you name it: `./e2e.sh --only installer`.

## Rules

| Item | Instruction |
|------|-------------|
| Where | Terminal L (the laptop), directory `~/dev/scripts/catalog-server`. |
| Environment | `export CLOUD_ENV=dev`. |
| Stop rule | The test stops at the first failed check and names it. Fix that, then run it again: it starts with a purge, so it is safe to repeat. |
| Evidence | Paste the last lines of a passing run on tracker item HOST-31. |

## Before you start

- [ ] The host exists and `connect_server catalog-dev` works ([TEST-EC2-CATALOG.md](../guides/TEST-EC2-CATALOG.md)).
- [ ] The role ARNs are filled in `catalog-host.conf` (HOST-5). Without them the installer stops with exit 11 and the case "first install" cannot pass.
- [ ] `./cat-ctl.sh build --deb` has built both packages.
- [ ] `./api-keys.sh` and `./api-token.sh` have created the key pair and the test token.

## 1. Pre-flight

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./installer-preflight.sh --env "$CLOUD_ENV"; echo "exit $?"` | one `ok` line each for: the two local package files, the token public key, the token private key, the test token, `openssl`, `timeout`, the role ARNs, passwordless sudo, the host system `ubuntu 24.04`; last line `exit 0` | every `missing ...` line says what to run; nothing was changed on the host |

## 2. The test

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./installer-e2e.sh --env "$CLOUD_ENV"; echo "exit $?"` | one `pass: ...` line per case, in the order of the table below; then `passed N` and `exit 0` | `fail: ...` names the case, `stopped after N passed checks` follows and the exit is 1 |
| 2 | Owner | [ ] | `./installer-e2e.sh --env "$CLOUD_ENV"; echo "exit $?"` | the same result again | a different result: report it as a defect |

### The cases, in order

| Case | What must happen |
|------|------------------|
| clean start | `purge --database` exits 0 |
| both packages | `aws-cli` exits 0; both `.deb` files install with `dpkg -i` without running the installer |
| refused calls | no key on a fresh host, `--drop-data` without `--yes`, `--check` with `--reset-passwords`, a file holding a private key header, an empty file: each exits 2. `--check` with a valid key before the install exits 1 with `missing:` lines. A sync config in which no profile gives AWS credentials exits 11; the test puts the config back |
| first install | `install` exits 0 and prints `created`; the read API answers 401 without a token and 200 with the test token; `--check` exits 0 |
| second install | exits 0, prints no `created`, and the server unit was not restarted |
| one bad profile | with one profile that gives no AWS credentials the installer prints a warning with its name and exits 0; the test puts the config back |
| new passwords | `--reset-passwords` exits 0; the read API answers 401 and 200 as before |
| key swap | a second public key installs (exit 0) and is the installed key; the test token of the first key now gets 401; the first key installs again and the token gets 200 |
| control | for `server`, `sync` and `all`: `stop` leaves the units `inactive`, `start` makes them `active`, `restart` exits 0; `restart nope` exits 2 |
| logs | `logs` of each target with `--lines 5` exits 0; `--lines 0` exits 2; `--follow` ends on an interrupt without an error |
| remove | `purge --database` exits 0 and the data files are gone; the sync package is gone; a second `purge` prints `already removed` |

A private key never leaves this machine: the case "a private key as the key" uploads a text file that holds only the key header.

## Settings

| Key in `installer-e2e.conf` | Meaning |
|-----------------------------|---------|
| `ALLOWED_ENVS` | Environments the test may wipe. |
| `REQUIRED_OS_ID`, `REQUIRED_OS_VERSION` | The system the host must run. |
| `PROBE_PATH`, `PROBE_BODY`, `STATUS_UNAUTHORIZED`, `STATUS_OK` | The read API request and the statuses expected. |
| `CODE_USAGE`, `CODE_AWS` | Installer exit codes checked. |
| `BAD_PROFILE` | A profile name that no host has, for the two cases without AWS credentials. |
| `JWT_INSTALLED`, `DATA_MARKER` | Where the installer puts the token public key; a file that exists only while the data exists. |
| `PRIVATE_KEY_HEADER` | Text of the refused key file. |
| `SERVER_WAIT_SECONDS`, `SERVER_POLL_SECONDS`, `FOLLOW_SECONDS`, `LOG_LINES`, `WORK_PREFIX` | Waits, sizes and the work directory name. |

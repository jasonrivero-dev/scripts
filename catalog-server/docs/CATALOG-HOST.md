# `catalog-host.sh`: install and run the catalog on its host

`catalog-host.sh` runs on the laptop and installs the packaged catalog (`novarc-catalog-sync` and `novarc-catalog-server`) on the catalog host over ssh, then checks and controls it. It uploads the built packages and the token public key and runs the installer the package carries (`catalog-install`); it never uploads a repository script and installs nothing on the host except the AWS CLI (HOST-35). Settings, host rows and role ARNs are in `catalog-host.conf`. Usage: `./catalog-host.sh --help`.

The scenarios below are the spec of the script. Every Expected text in a scenario that runs `./catalog-host.sh` is checked by `bash tests/catalog-host.test.sh` against the fake host; the host-creation steps and the real roles are in [CATALOG-HOST-LIVE-TEST.md](CATALOG-HOST-LIVE-TEST.md).

## Rules

| Item | Instruction |
|------|-------------|
| Local directory | Run every command from `~/dev/scripts/catalog-server`, in Terminal L (the laptop). |
| Environment | `export CLOUD_ENV=dev` once; `prod` runs the same commands against the prod rows. |
| Output | A log line is shown here by its text only; each line starts with a time stamp and `log`, `warn` or `error`. |
| Repeat | Every command is safe to run again: it prints `already ...` and changes nothing when the work is done, `created` when it did the work. |
| Stop rule | Compare each result with **Expected**. If it differs, follow **If it differs** and stop there. Tick `[x]` only after the expected result. |

### Exit codes

| Code | Meaning |
|------|---------|
| 0 | Done, or already done. |
| 1 | A failure or a missing item. |
| 2 | A wrong command, option or target. |
| 11 | `install` only: the installer found no AWS credentials for a profile of the sync config. |

## Before you start

- [ ] The host exists and `connect_server catalog-dev` works ([CATALOG-HOST-LIVE-TEST.md](CATALOG-HOST-LIVE-TEST.md), sections 2 and 3).
- [ ] The six role ARNs (HOST-5) are filled in the `PROFILE` rows of `catalog-host.conf` for the environment; an empty one stops `install` and `config` before any remote call.
- [ ] Both packages are built: `./cat-ctl.sh build --deb` (the output directory is `CATALOG_REPO/target/debian`).
- [ ] The token public key exists in `STATE_DIR` (`api.conf`); a file holding a private key is refused.

## 1. A new host: step 0 to config

<!-- scenario: a -->

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" check; echo "exit $?"` | `missing profile file`, `exit 1` | `cannot reach`: the host or the ssh alias is wrong ([CATALOG-HOST-LIVE-TEST.md](CATALOG-HOST-LIVE-TEST.md), section 3) |
| 2 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" aws-cli; echo "exit $?"` | `aws-cli: signature of awscli-exe-linux-x86_64.zip verified with key FB5DB77FD5C118B80511ADA8A6310ACC4672475C`, `(created)`, `exit 0` | `does not verify with the pinned key` or `key fingerprint`: nothing was installed; stop and report the line |
| 3 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" install; echo "exit $?"` | `package novarc-catalog-sync: installed`, `package novarc-catalog-server: installed`, `profile file: created`, `sync config: 9 aws_profile line(s) added`, `exit 0` | see section 7 |
| 4 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" config; echo "exit $?"` | `profile file: already`, `ok profile ota3-dev gives credentials`, `ok profile ota3-prod gives credentials`, `ok profile swr-test gives credentials`, `ok profile novai-test gives credentials`, `ok profile novai-prod gives credentials`, `ok profile cat-prod gives credentials`, `exit 0` | `fail profile NAME gives no credentials:` and AWS's reason. `AccessDenied`: the role ARN of that profile or the instance role is wrong; every profile is still checked |

## 2. The same again

Nothing changes on the second run.

<!-- scenario: a -->

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" aws-cli; echo "exit $?"` | `aws-cli: already installed`, `exit 0` | a download line: report it as a defect |
| 2 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" install; echo "exit $?"` | `package novarc-catalog-sync: already installed`, `package novarc-catalog-server: already installed`, `profile file: already`, `sync config: already has the aws_profile lines`, `exit 0` | `created` for a package: the version built locally is newer than the host; that is an upgrade, not a defect |
| 3 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" config; echo "exit $?"` | `profile file: already`, `exit 0` | a changed ARN rewrites the file and keeps the old one as `<file>.bak-<UTC time>` |

## 3. Status of a healthy host

<!-- scenario: healthy -->

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" status; echo "exit $?"` | `ok catalog-ctl status all`, `ok package novarc-catalog-sync 1.0.0 equals the local .deb`, `ok bucket cat-prod`, `ok bucket novai-prod`, `ok bucket novai-test`, `ok bucket swr-test`, `ok timer novarc-catalog-sync.timer enabled and active`, `ok sync run exited 0`, `ok robot data 'swr-test' reported, 0 failed`, `exit 0` | any `fail` line names the item; the command exits 1 |

## 4. Start, stop, restart and logs

`start`, `stop` and `restart` take `server`, `sync` or `all` (default `all`) and return the exit code of `catalog-ctl`. `logs` prints the last 100 journal lines by default; `--follow` keeps printing until Ctrl-C and then exits 0.

<!-- scenario: healthy -->

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" stop; echo "exit $?"` | `exit 0` | exit 1: `status` shows which unit is still active |
| 2 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" start sync; echo "exit $?"` | `exit 0` | exit 1: `logs sync` shows why |
| 3 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" restart server; echo "exit $?"` | `exit 0` | exit 1: `logs server` shows why |
| 4 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" logs --lines 20; echo "exit $?"` | `exit 0` | no lines: the journal of the services is empty |
| 5 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" restart nope; echo "exit $?"` | `restart: unknown target nope (use: server sync all)`, `exit 2` | no remote call is made for an unknown target |
| 6 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" logs server --lines 0; echo "exit $?"` | `logs: --lines needs a whole number of 1 or more`, `exit 2` | — |

## 5. Remove the catalog

`purge` removes both packages and keeps the data. `purge --database` first runs the installer with `--drop-data --yes`, so the database is gone too. After a plain `purge` the installer is gone while the data stays: `purge --database` then exits 1 and says to run `install` first.

<!-- scenario: healthy -->

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" purge --database; echo "exit $?"` | `database: removed`, `package novarc-catalog-server: already removed`, `package novarc-catalog-sync: removed`, `exit 0` | `exit 1`: a package could not be removed; the line names it |
| 2 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" purge; echo "exit $?"` | `package novarc-catalog-sync: already removed`, `exit 0` | — |

## 6. Build and install in one command

`./cat-ctl.sh deploy [--env NAME]` builds both packages, checks their content, and runs `./catalog-host.sh [--env NAME] install`. It returns the exit code of the install. When the build or the content check fails it prints `deploy: build failed, nothing was installed on the host` and exits 1. Its results are the same as section 1, step 3. See [CAT-CTL.md](CAT-CTL.md).

## 7. When a command fails

Each row starts from the state its **Step** names, not from the previous row.

<!-- scenario: failures each -->

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| F1 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" install; echo "exit $?"` | `install: PROFILE dev/ota3-dev has no role ARN in catalog-host.conf`, `exit 1` | Fill the ARN in the `PROFILE` row (HOST-5). No remote call was made. |
| F2 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" install; echo "exit $?"` | `install: no novarc-catalog-sync package in`, `build it with: ./cat-ctl.sh build --deb`, `exit 1` | Run the build command shown. No remote call was made. |
| F3 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" install; echo "exit $?"` | `install: token public key`, `is missing or empty`, `exit 1` | Create the key pair with `./api-keys.sh`. No remote call was made. |
| F4 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" install; echo "exit $?"` | `exit 11` | The installer found no credentials for a profile: run `config`, fix the ARN or the instance role, run `install` again. |
| F5 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" aws-cli; echo "exit $?"` | `does not verify with the pinned key`, `exit 1` | Nothing was installed; report the line. Never change the pinned fingerprint to make it pass. |
| F6 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" config; echo "exit $?"` | `fail profile ota3-dev gives no credentials:` and AWS's reason, `ok profile cat-prod gives credentials`, `exit 1` | The role ARN of the named profile is wrong, or the instance profile does not allow assuming it. |
| F7 | Owner | [ ] | `./catalog-host.sh --env "$CLOUD_ENV" check; echo "exit $?"` | `check: cannot reach`, `exit 1` | The host is stopped, its address changed (`/etc/hosts`), or the security group does not allow your address. |

## Settings

| Key in `catalog-host.conf` | Meaning |
|----------------------------|---------|
| `HOST=env\|alias\|transport\|user\|region` | One row per environment; `transport` is `ssh`. |
| `PROFILE=env\|name\|role ARN` | One row per AWS profile the sync config uses; written to the profile file on the host. `install` also adds the matching `aws_profile` lines to `/etc/novarc/catalog/catalog-sync.toml` (mapping of the repository config). |
| `AWS_CLI_*` | Download URL, minimum version, pinned signing-key fingerprint and key file, tools and their packages. |
| `INSTALLER`, `CTL` | Paths of `catalog-install` and `catalog-ctl` on the host. |
| `DEFAULT_ENV` | The environment used without `--env`. |

# Live test of catalog-host.sh (check and status only)

This document owns the order of the live test tracked as decision-tracker item TEST-6. It
covers only `check` and `status` — the only two commands built so far (TRD Step 1 and Step
2, [projects/catalog-host/TRD.md](../../projects/catalog-host/TRD.md)). `install` and
`config` are not built yet (TRD Step 3 and Step 4); this document does not test them, and it
is **not** the final `docs/CATALOG-HOST.md` scenario document the TRD names in Step 5 — that
one is written once all four commands exist and is checked against every line in it.

## 0. What is tested and where

Proves that `catalog-host.sh`'s conf loading, ssh reachability, and `check`/`status` logic
work against a real EC2 host — not just the fake `ssh`/`scp` of
`tests/catalog-host.test.sh`.

- **Account:** `novai-dev` (HOST-1: the dev host lives here).
- **Env name:** `dev`, the `DEFAULT_ENV` of `catalog-host.conf`.
- **Directory:** run every `./catalog-host.sh` command from `~/dev/scripts/catalog-server`.
- **Data changed on the host:** nothing by the script (`check` and `status` are read-only).
  Section 6 below is optional and installs a package by hand, outside the script.
- **Needs:** AWS console or CLI access to `novai-dev` to launch an EC2 instance and a
  security group; an SSH key pair you control; `ssh` access configured so
  `ssh <alias-or-address>` works with no extra flags (the script passes none beyond
  `SSH_OPTIONS` and a connect timeout).

Tick `[ ]` only when the step matches **Expected**. When a step differs, follow the named
row and stop there.

## 1. Decide before you create the instance (your AWS-account choices)

`catalog-host.sh` has no opinion on these; nothing below is invented for you — fill in your
own values when you reach section 2.

| Choice | What it affects | Note |
|--------|------------------|------|
| AMI / OS | `status` runs `dpkg-query`, and the package is a `.deb` — the AMI must be Debian- or Ubuntu-based. | A Red Hat/Amazon Linux AMI will not work with this package. |
| Default SSH user of that AMI | Must match `catalog-host.conf`'s `HOST` row. | **Flag:** the `dev` row is currently `HOST=dev\|\|\|ec2-user\|us-west-2` — `ec2-user` is the Amazon Linux convention. A stock Ubuntu AMI defaults to `ubuntu`, not `ec2-user`. Either pick an AMI/cloud-init that provisions an `ec2-user` account, or change that row's user field to match the AMI you actually use — `ssh` fails at the very first `check` otherwise. |
| Instance type, VPC, subnet, key pair | Your account's own choices. | Not scripted (HOST-12: creating AWS resources is explicitly out of scope of `catalog-host.sh`). |
| Security group | Must allow inbound TCP 22 from wherever you'll run `catalog-host.sh`. | Scope it to your own IP/VPN range, not `0.0.0.0/0`. |
| IAM instance role | Only matters once `config` exists and writes the AWS profile file — skip it for this test unless you also do the optional hand-install in section 6 and want to try the bucket-read lines of `status` for real. | The 7 role ARNs this needs do not exist yet either (HOST-5). |

## 2. Create the EC2 instance (console)

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | EC2 console, region `us-west-2`, account `novai-dev`: Launch instance, using the AMI/type/VPC/subnet/key pair/security group from section 1 | instance reaches state `running` with an address you can reach | — |
| 2 | Owner | [ ] | `ssh -i <your key> <user>@<address>` (manual, not the script) | you reach a shell prompt on the host | connection refused/timeout: fix the security group or address before going further — `catalog-host.sh` needs the same reachability and will not fix it for you |
| 3 | Owner | [ ] | on that shell: `sudo -n true; echo $?` | `0` (passwordless sudo) | non-zero: TRD assumption A2 requires passwordless sudo for this user; `check` below will report it missing but will not stop early |

The instance needs no clone of this repository (HOST-11) — `catalog-host.sh` copies
whatever it needs over ssh/scp itself, once `install`/`config` exist.

## 3. Point catalog-host.conf at the real host

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | Edit the `dev` `HOST` row in `catalog-host.conf` to `HOST=dev\|<alias-or-address>\|ssh\|<user>\|us-west-2`, matching section 1's SSH user | — | — |
| 2 | Owner | [ ] | If you used an alias, add it to `~/.ssh/config` so plain `ssh <alias>` works | `ssh <alias>` reaches the host with no extra flags | — |

Do not commit this file with the real address filled in until TEST-6 is decided — "nothing
is committed before you have tested" is the standing rule for this change.

## 4. Run check (expected: everything missing, changes nothing)

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env dev check` | one line per item, each `missing` or `ok`: `missing passwordless sudo for <user>` (unless section 2 step 3 showed `0`), `missing prerequisite psql`/`aws`/`python3`/`pg_isready` for whichever the AMI lacks, `missing package novarc-catalog-sync`, `missing database catalog`, `missing env file /etc/novarc/catalog/catalog.env`, `missing profile file /var/opt/novarc/.aws/config`, `missing timer novarc-catalog-sync.timer enabled and active`; exit `1` | an `ok` line this early just means the AMI already has that piece — not wrong, continue. Anything else (crash, "unbound variable", a hang): stop and send the output |

## 5. Run status (expected: fails cleanly, reports why)

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env dev status` | first line `fail package novarc-catalog-sync is not installed`; later lines report the config/buckets/timer/sync as failing too (nothing is installed yet); exit `1`; no stack trace | a different kind of error (ssh timeout, "unbound variable", a hang): stop and send it — that is a real defect, not the expected empty-host result |

## 6. (Optional) Hand-install, to see status's installed-host path for real

Not what `catalog-host.sh install` will eventually do — that command is not built yet. A
manual stand-in only, so `status`'s installed-host logic can be proven against a real
package before TRD Steps 3 and 4 exist. Skip this section if the empty-host result above is
all you need right now.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./cat-ctl.sh build --deb` (laptop) | a `.deb` appears under `$HOME/dev/catalog-server/target/debian` | — |
| 2 | Owner | [ ] | `scp` that `.deb` to the host, then `ssh ... sudo dpkg -i <file>.deb` (manual) | package installs on the host | — |
| 3 | Owner | [ ] | `./catalog-host.sh --env dev status` | the package line now reads `ok package novarc-catalog-sync <version>`; the database/profile-file/timer lines still `fail`, since nothing built yet sets those up | — |

## 7. Closing validation and cleanup

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `bash tests/catalog-host.test.sh` | last line `passed 80, failed 0` (fake host — confirms the live run above came from the real host's state, not a code change) | a `FAIL` line: send the output |
| 2 | Owner | [ ] | EC2 console: terminate the instance if it was only created for this test, or leave it running if you intend to keep it as the standing `dev` host for later `install`/`config` testing | — | — |
| 3 | Owner | [ ] | Record the real `check`/`status` output on tracker item TEST-6 (`owner_said`, quoting it) | TEST-6 can move from `open` toward `decided` | — |
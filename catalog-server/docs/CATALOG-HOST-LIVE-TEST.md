# Live test: `catalog-host.sh`

This live test covers the commands currently implemented: `check` and `status` (TRD Steps
1–2, [projects/catalog-host/TRD.md](../../projects/catalog-host/TRD.md)). `install` and
`config` are not built yet (TRD Steps 3–4), so this is not the final `docs/CATALOG-HOST.md`
scenario guide (TRD Step 5).

## Test scope and rules

| Item | Instruction |
|------|-------------|
| Test | Verify `check` and `status` on a real EC2 host, including SSH access and host state. |
| Local directory | Run every command from `~/dev/scripts/catalog-server`. |
| Terminals | Use two terminals. Terminal L is on the laptop: every command in this document runs there, including `connect_server`, `exec_server` and `cp_server`. Terminal H is only for a session opened on the host by `connect_server`: a prompt `ubuntu@ip-...` means you are on the host; type `exit` to come back. |
| Host changes | `check` and `status` do not change host configuration. The optional package test in section 6 installs a package manually. |
| AWS resources | The operator creates and removes them; `catalog-host.sh` does not (HOST-12). |
| Evidence | Record the real `check` and `status` output on tracker item TEST-6. |

### Stop rule

1. Compare each result with **Expected**.
2. If it differs, follow **If it differs**.
3. Stop at that step; do not continue past an unexplained failure.
4. Tick `[x]` only after confirming the expected result.

### Before starting

- [ ] Access to the `novai-dev` AWS account and permission to launch EC2 resources.
- [ ] Permission to create an EC2 key pair (section 2, step 2) and to save its `.pem` file in `~/.ssh`.
- [ ] Your current public IP, for the security group inbound SSH rule.
- [ ] Permission to edit `~/.ssh/config` and the local `dev` `HOST` row in `catalog-host.conf`.

## 1. Test environment

Use these exact values for this run. The catalog is one global server in its own AWS account; `novai-dev` is the first environment.

| Setting | Required value | Reason / constraint |
|---------|----------------|---------------------|
| AWS account | `novai-dev` | Dev-host account (HOST-1). |
| Environment name | `dev` | `DEFAULT_ENV` in `catalog-host.conf`. |
| Region | `us-west-2` | The robot data buckets and the other catalog profiles are in this region. |
| Instance type | `t3.medium` (2 vCPU, 4 GB), x86_64 | Enough for PostgreSQL, `catalog-sync` and the server on one box; the production size (`t3.large` or `m6i.large`) is decided after timing with real data. |
| AMI / OS | Ubuntu 24.04 | The `.deb` packages need libc6 >= 2.38, and `status` runs `dpkg-query`; a Red Hat or Amazon Linux AMI does not work. |
| Disk | 30 GB gp3 | Room for the database, the package files and the logs. |
| SSH user | `ubuntu` | The default user of the Ubuntu AMI. **Flag:** the `dev` row of `catalog-host.conf` has `ec2-user`; section 3 sets the user to `ubuntu`, or `ssh` fails at the first `check`. |
| Security group | Inbound TCP 22 only, from your own IP; no other inbound rule | The server listens on `127.0.0.1:8480` only (HOST-17); TLS and Caddy come later. Never `0.0.0.0/0`. |
| Key pair | A new key pair `DEV-Catalog-Server`, used only for this host | Other keys (`cat-dev-bastion`, `novapi-ssh`) open other hosts; reusing one widens access to this host. |
| VPC, subnet | Your account's own choices; the security group is created in the same VPC as the instance | Not scripted. |
| IAM instance role | Skip for the test of `check` and `status`; needed once `config` exists | `config` writes the AWS profile file; the 6 role ARNs it needs are in HOST-5 and are not created yet. |

## 2. Create the EC2 instance

Create one dev host in the account and region in section 1. Use the specified values even if AWS changes the console labels.

| Step | Who | Status | Action | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | AWS access portal: open account `novai-dev` with the administrator role, then the EC2 console; set the region selector (top right) to `us-west-2` (Oregon) | the console shows `Oregon` and the EC2 dashboard of `novai-dev` | wrong account name in the top right: sign out of the portal tab and open `novai-dev` again |
| 2 | Owner | [ ] | EC2, Network & Security, Key Pairs, Create key pair: name `DEV-Catalog-Server`, type `ED25519`, format `.pem`; the browser downloads `DEV-Catalog-Server.pem` | the key pair is listed; the file is in your downloads folder | the name exists and you lack its `.pem`: create `DEV-Catalog-Server-2` and use it below. Never `cat-dev-bastion` or `novapi-ssh` |
| 3 | Owner | [ ] | `mkdir -p ~/.ssh && mv ~/Downloads/DEV-Catalog-Server.pem ~/.ssh/ && chmod 400 ~/.ssh/DEV-Catalog-Server.pem && ls -l ~/.ssh/DEV-Catalog-Server.pem` | one line starting `-r--------` | the file is not in `~/Downloads`: use the path your browser reports |
| 4 | Owner | [ ] | EC2, Network & Security, Security Groups, Create security group: name `catalog-dev-ssh`, description `catalog dev host: SSH from owner`, the same VPC as the instance (the launch screen shows it under Network); Inbound rules: one rule, Type `SSH`, Port `22`, Source type `Custom`, your IPv4 address followed by `/32`; leave Outbound as is | the group is created with exactly one inbound rule, source your IPv4 address `/32` | a source of `0.0.0.0/0`: edit the rule to your IPv4 `/32`; never leave it open |
| 5 | Owner | [ ] | EC2, Instances, Launch instances: Name `catalog-dev`; Application and OS Images: Quick Start `Ubuntu`, `Ubuntu Server 24.04 LTS`, architecture `64-bit (x86)` | the AMI line says Ubuntu 24.04 and x86_64 | a different architecture (Arm): switch it, the `.deb` is `amd64` |
| 6 | Owner | [ ] | Same screen: Instance type `t3.medium`; Key pair name: select `DEV-Catalog-Server` (not `cat-dev-bastion`, not `novapi-ssh`); not in the list: `Create new key pair` with the step 2 values, then step 3; Network settings, Edit: your VPC and a subnet with a public address, Auto-assign public IP `Enable`, Select existing security group `catalog-dev-ssh`; Configure storage: `30` GiB (the screen shows 8 by default), `gp3` | the summary on the right shows 1 instance, `t3.medium`, 30 GiB | no public address in the subnet: pick a public subnet, otherwise `ssh` cannot reach the host |
| 7 | Owner | [ ] | Same screen, Advanced details: leave the IAM instance profile empty (it is added when `config` needs it); Launch instance | `Successfully initiated launch of instance`, then the instance reaches state `running` with `2/2 checks passed` (a few minutes) | `Failed`/`Pending` for long: open the instance, Status checks, and send the text shown |

- **Changed address:** If the instance has no Elastic IP, its public address changes after stop/start. Edit the `catalog-dev` line of `/etc/hosts` (section 3, step 2).
- **Repository on host:** Not required (HOST-11). Future `install`/`config` commands copy required files over SSH/SCP.

## 3. Make the laptop reach the host

Run every step in Terminal L (the laptop), except step 6: it opens a session on the host, so run it in Terminal H and type `exit` there. The host address is the public IPv4 address on the instance's detail page in the EC2 console.

| Step | Who | Status | Command | Note | Expected | If it differs |
|------|-----|--------|---------|------|----------|---------------|
| 1 | Owner | [x] | `cd ~/dev/scripts/catalog-server && grep '^HOST=dev' catalog-host.conf` | | `HOST=dev\|catalog-dev\|ssh\|ubuntu\|us-west-2` | another alias or user: edit the `dev` `HOST` row to that line |
| 2 | Owner | [x] | `getent hosts catalog-dev` | | one line: the public address from the EC2 console, then `catalog-dev`; skip steps 3 and 4 | no output: do steps 3 and 4; a different address than the console shows (after a stop and start): edit that one line of `/etc/hosts`, then skip steps 3 and 4 |
| 3 | Owner | [x] | `read -r HOST_ADDR` | Only if step 2 printed nothing. On its own line; paste the public address. | the prompt returns | — |
| 4 | Owner | [x] | `printf '%s catalog-dev\n' "$HOST_ADDR" \| sudo tee -a /etc/hosts` | Only if step 2 printed nothing. | the line is printed; `getent hosts catalog-dev` now prints it | — |
| 5 | Owner | [x] | `grep -A4 'Host catalog-dev' ~/.ssh/config` | | exactly these lines: `Host catalog-dev`, `HostName catalog-dev`, `User ubuntu`, `IdentityFile ~/.ssh/DEV-Catalog-Server.pem`, `IdentitiesOnly yes` | no output or other values: add or fix the block |
| 6 | Owner | [x] | `connect_server catalog-dev` | Functions are in `bashrc/.functions`. Answer `yes` to the host-key question; it is asked once per name and `catalog-host.sh` cannot answer it. | the banner `Ubuntu 24.04` and a prompt `ubuntu@ip-...`; type `exit` | `command not found`: `source ~/dev/scripts/bashrc/.functions`; `SSH key is missing`: `~/.ssh/DEV-Catalog-Server.pem` is not there; `Permission denied (publickey)`: the key file is not mode 400; timeout: the address in `/etc/hosts` is out of date or the security group source is not your current IPv4 `/32` |
| 7 | Owner | [x] | `exec_server catalog-dev 'echo reached'` | | `reached`, with no question asked | `Host key verification failed.`: step 6 was not done |
| 8 | Owner | [x] | `exec_server catalog-dev 'sudo -n true; echo $?'` | | `0` (passwordless sudo) | non-zero: TRD assumption A2 requires passwordless sudo for this user; `check` reports it missing but does not stop early |
| 9 | Owner | [x] | `exec_server catalog-dev 'lsb_release -rs; uname -m; df -h /'` | | `24.04`, `x86_64`, a table whose `Size` is about 29G for `/` | another release or architecture: terminate the instance and redo section 2 from step 5 |

> Do not commit `catalog-host.conf` with the real host address before TEST-6 is decided.
> Nothing is committed before the live test is complete.

## 4. Run check (expected: everything missing, changes nothing)

Start in `~/dev/scripts/catalog-server`, after section 3 step 9 passed.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env dev check; echo "exit $?"` | One `ok` or `missing` line for each item below; the last line is `exit 1` because this host is not configured:<br><br>- Passwordless sudo for `ubuntu` (unless section 3, step 8 confirmed it).<br>- Prerequisites: `psql`, `aws`, `python3`, `pg_isready` (one line per command).<br>- Package `novarc-catalog-sync`.<br>- Database `catalog`.<br>- Env file `/etc/novarc/catalog/catalog.env`.<br>- Profile file `/var/opt/novarc/.aws/config`.<br>- Timer `novarc-catalog-sync.timer` enabled and active. | `check: cannot reach catalog-dev over ssh as ubuntu`: section 3 step 6 or 7 is not done; `ok` for an item is acceptable if the AMI already has it; a crash, `unbound variable`, hang, or other unexpected output: stop and send the output |

## 5. Run status (expected: fails cleanly, reports why)

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./catalog-host.sh --env dev status; echo "exit $?"` | Expect these failures on the empty host:<br><br>- `fail package novarc-catalog-sync is not installed`.<br>- Config file missing or wrong mode/owner.<br>- No `[robot_data.*]` tables in the installed config, so bucket checks cannot run.<br>- Timer is not enabled and active.<br>- Sync run exits non-zero.<br><br>The last line is `exit 1`; no stack trace. | SSH timeout, `unbound variable`, hang, or another unexpected error: stop and report it as a defect. |

## 6. (Optional) Hand-install, to see status's installed-host path for real

Use this optional manual stand-in to test `status` with a real package before `install` and
`config` are built. Skip it if the empty-host result is sufficient. These steps do not test
the future `catalog-host.sh install` behavior.

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./cat-ctl.sh build --deb` | a `.deb` appears under `$HOME/dev/catalog-server/target/debian` | — |
| 2 | Owner | [ ] | `read -r DEB` | the prompt waits: paste the full path of that `.deb` and press Enter; `echo "$DEB"` then prints it | an empty line: run it again |
| 3 | Owner | [ ] | `cp_server catalog-dev "$DEB"` | the file is uploaded to `/home/ubuntu/` | `SSH key is missing`: see section 3 step 6 |
| 4 | Owner | [ ] | `exec_server catalog-dev "sudo dpkg -i /home/ubuntu/$(basename "$DEB")"` | `Setting up novarc-catalog-sync` | a dependency error: send the output |
| 5 | Owner | [ ] | `./catalog-host.sh --env dev status` | Package line: `ok package novarc-catalog-sync <version>`. This package install alone does not configure the database, AWS profiles, or timer. Check the config, bucket-access, timer, and sync results against the actual host; the overall command should still exit `1` until the host is configured. | — |

## 7. Closing validation and cleanup

| Step | Who | Status | Action | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `bash tests/catalog-host.test.sh` | last line `passed 80, failed 0` (fake host — confirms the live run above came from the real host's state, not a code change) | a `FAIL` line: send the output |
| 2 | Owner | [ ] | EC2 console: terminate the instance if it was only created for this test, or leave it running if you intend to keep it as the standing `dev` host for later `install`/`config` testing | — | — |
| 3 | Owner | [ ] | Record the real `check`/`status` output on tracker item TEST-6 (`owner_said`, quoting it) | TEST-6 can move from `open` toward `decided` | — |
# Test Bastion Access (HUB-106)

How to open the tunnels to the test environment's Aurora cluster and OpenSearch domain
(`--env test` of `cloud-tunnel.sh`, `cloud-bastion-check.sh`, `cloud-ingest.sh`). This document owns
the bastion access procedure. The ingest itself is in
[dev_cloud_synthetic_data_ingest_runbook.md](dev_cloud_synthetic_data_ingest_runbook.md), section 6.

Run every command from `~/dev/scripts/novhub-local-stack`.

## 1. Facts

| Item | Value |
|---|---|
| AWS account | novai-test, 978364618948 |
| AWS profile | `novai-test` (`TEST_AWS_PROFILE` in `cloud-env.env`) |
| Region | us-west-2 |
| Bastion | `ec2-bastion-host`, instance `i-0eb46e8ab29019e6b`, Amazon Linux, running, SSM online |
| Bastion public IP | 44.249.212.183 (`NOVAI_TEST_BASTION_HOST` in `bashrc/.functions`) |
| Bastion login user | `ec2-user` (`NOVAI_TEST_BASTION_USER`) |
| Bastion original key pair | `bastion-ssh`; its private half is not held locally and AWS cannot return it |
| Local key used by the scripts | `~/.ssh/bastion-ssh.pem` (`NOVAI_TEST_BASTION_KEY`), created by `cloud-bastion-key.sh` |
| Bastion security group | `sg-0a8d07931bf0a9948` |
| VPC (bastion, Aurora, OpenSearch) | `vpc-017b69c137c6c4070` |
| Aurora cluster | `novarc-novai-test-aurora-cluster`, security group `sg-0f3a4c19ce34f09e6`, port 5432 |
| OpenSearch domain | `novcloud-domain`, security group `sg-013d252dde5a6f205`, port 443 |
| Dev bastion | `cat-dev` in novai-dev; `--env dev` always uses it and nothing here changes it |

## 2. What the procedure changes

- A new ed25519 key is created on this machine, mode 0600, at the local key path.
- Its public half is appended to `/home/ec2-user/.ssh/authorized_keys` on the test bastion through SSM
  send-command. The original `bastion-ssh` key keeps working. There is no script that removes the added line.
- Nothing else in AWS is created, changed or deleted.

## 3. Steps

| Step | Who | Status | Command | Expected | If it differs |
|---|---|---|---|---|---|
| 1 | You | [ ] | `aws sso login --profile novai-test` | `Successfully logged into Start URL` | Stop and report the error. |
| 2 | You | [ ] | `./cloud-bastion-find.sh --env test` | Identity ARN starts `arn:aws:sts::978364618948:assumed-role/AWSReservedSSO_AdministratorAccess_`; one instance `ec2-bastion-host` running in `vpc-017b69c137c6c4070`; the same instance listed under SSM with ping `Online` | A different instance or VPC: report it, section 1 needs updating. |
| 3 | You | [ ] | `./cloud-bastion-key.sh --env test` | `created: <home>/.ssh/bastion-ssh.pem`, then `created` | `already exists` on the key line is fine. `already authorized` means the public key is on the bastion. `TargetNotConnected`: the SSM agent on the bastion is offline, report it. `AccessDeniedException`: the role cannot run SSM send-command, report it. |
| 4 | You | [ ] | `ls -l ~/.ssh/bastion-ssh.pem` | Starts with `-rw-------` | Run `chmod 600 ~/.ssh/bastion-ssh.pem`. |
| 5 | You | [ ] | `./cloud-bastion-check.sh --env test` | Optional on test. It runs a command over SSH on the bastion, and on the test bastion that command returned no output, so both hosts show `NOT reachable` while steps 6 and 7 pass. Steps 6 and 7 are the proof of reachability. | Skip to step 6. |
| 6 | You | [ ] | `./cloud-tunnel.sh open --env test` | Both forwards report open | Report the output. |
| 7 | You | [ ] | `./cloud-check.sh --env test` | `db.ok` true and `opensearch_basic_auth.ok` true. `opensearch_sigv4.ok` is false with only `health=403`: the SigV4 identity is mapped to `opensearch-API-role`, which lacks `cluster:monitor/health`, and its `_count` call passes | Any other error, or a `count=` failure: report the output. |
| 8 | You | [ ] | Continue at section 6 of the ingest runbook, step `./perf-rank-robots.sh --target test --robot-id 1555` | The rank is recorded as `R` | Report the output. |
| 9 | You | [ ] | `./cloud-tunnel.sh close --env test` after the ingest | Both forwards report closed | Report the output. |

## 4. Failures of step 5

A `NOT reachable` line with no output from the bastion is the unexplained case above. The causes below apply when SSH itself fails or the bastion prints `__TCP_CLOSED__`.

| Message | Cause | Fix |
|---|---|---|
| `SSH key is missing or unreadable` | The key file is not at `~/.ssh/bastion-ssh.pem` | Redo step 3 and step 4. |
| `Permission denied (publickey)` | The public key is not in the bastion's `authorized_keys`, or the user is wrong | Redo step 3. If the login user is not `ec2-user`, change `NOVAI_TEST_BASTION_USER` in `bashrc/.functions`. |
| Timeout reaching the bastion | `sg-0a8d07931bf0a9948` does not allow SSH (port 22) from your public IP | Add an inbound rule for port 22 from your IP, or use a network that is already allowed. |
| SSH works, database `NOT reachable from the bastion` | `sg-0f3a4c19ce34f09e6` has no inbound rule for port 5432 from `sg-0a8d07931bf0a9948` | Owner decision: add the rule. |
| SSH works, OpenSearch `NOT reachable from the bastion` | `sg-013d252dde5a6f205` has no inbound rule for port 443 from `sg-0a8d07931bf0a9948` | Owner decision: add the rule. |

## 5. Scripts and tests

| Script | Purpose |
|---|---|
| `cloud-bastion-find.sh --env test` | Read-only listing of the database VPC, EC2 instances and SSM-managed instances. |
| `cloud-bastion-key.sh --env test` | Creates the local key and authorizes its public half on the bastion. |
| `cloud-bastion-check.sh --env test` | Checks that the bastion reaches the database and OpenSearch. |
| `cloud-tunnel.sh open\|status\|close --env test` | Opens and closes the two forwards through the bastion. |
| `bash tests/cloud-bastion.test.sh` | Checks that `--env dev` still resolves to cat-dev and that `cloud-bastion-key.sh` behaves as described, with a fake `aws`. |

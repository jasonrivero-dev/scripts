# cloud-eb-capacity.sh: how to validate the one-profile-per-target change

This document tests `cloud-eb-capacity.sh`/`.py` after the switch from one AWS profile per
tier to one profile per target. It is read-only against AWS: no object, environment, or
setting is created or changed.

`cloud-eb-capacity.sh` passes `bash -n`; `cloud-eb-capacity.py` passes `python3 -m
py_compile` and an offline dry-run using fake AWS responses. Neither makes a real AWS call.
This document is the live-AWS check.

Run the steps in order, from the `novhub-local-stack` directory. Each step gives the command,
the expected result, and what to do if it differs. Paste the output of every step back
unchanged.

## Contents

| Step | What it does | Command |
| --- | --- | --- |
| 1 | Sign in to the shared SSO session | `aws sso login --sso-session novarc` |
| 2 | Run the report | `./cloud-eb-capacity.sh` |
| 3 | Read the per-target match status | (read the saved log) |
| 4 | Region-miss check for any "no environments found" result | `./cloud-eb-capacity.sh --region us-east-1` |
| 5 | Check the full JSON report | (read the saved JSON) |
| 6 | Check the test environment's load balancer idle timeout | (read the saved log) |
| 7 | Record results | this document |

## Before you start

```bash
cd ~/dev/scripts/novhub-local-stack
```

`TARGET_PROFILE` in `cloud-eb-capacity.py` maps every target to a profile:

| Target | Profile |
| --- | --- |
| `swr-dev` | `swr-staging` |
| `novai-dev` | `novai-dev` |
| `swr-test` | `swr-test` |
| `novai-test` | `novai-test` |
| `swr-prod` | `swr-prod` |
| `novai-prod` | `novai-prod` |

Region for every profile comes from `aws-profiles.conf`'s `DEFAULT_REGION`, parsed once by
`cloud-eb-capacity.sh`. Neither the profile names nor the region come from `cloud-env.env`.

## Step 1 - Sign in to the shared SSO session

```bash
aws sso login --sso-session novarc
```

**Expected:** one browser approval, then the terminal prints `Successfully logged into Start
URL ...`. This covers every profile `aws-profiles-setup.sh` writes (`sso_session = novarc`):
`swr-test`, `novai-test`, `swr-prod`, `novai-prod`, and `swr-staging` (used by `swr-dev`).

| Result | Meaning | What to do |
| --- | --- | --- |
| `novai-dev` reports an SSO or token error in step 2 | its profile block is a legacy entry with its own inline SSO fields, not `sso_session = novarc` | run `aws sso login --profile novai-dev` directly |
| `The config profile (...) could not be found` for another profile | the profile does not exist in `~/.aws/config` yet | run `./aws-profiles-setup.sh --only <profile>` (see `docs/HUB-111-S3-DISCOVERY-HOWTO.md` step 1), then retry |
| Browser approval does not finish | same as HUB-111 step 1's `login failed` | run the login command again and finish the approval |

## Step 2 - Run the report

```bash
mkdir -p .state/eb-capacity && chmod 700 .state/eb-capacity
./cloud-eb-capacity.sh > .state/eb-capacity/report.json 2> .state/eb-capacity/report.log
chmod 600 .state/eb-capacity/report.json .state/eb-capacity/report.log
```

stdout is the full JSON report; stderr is the human-readable tables. `.state/` is
gitignored; keeping the two in separate files makes steps 3-5 easier to read.

**Expected:** exits 0. The script reports per-target problems inside its own output rather
than failing the run, except two preconditions checked before anything else runs.

| Result | Meaning | What to do |
| --- | --- | --- |
| exits 1, `not found: .../aws-profiles.conf` | the file is missing or the path is wrong | confirm the printed path exists; report it, do not recreate the file yourself |
| exits 1, `DEFAULT_REGION missing from ...` | `aws-profiles.conf` has no `DEFAULT_REGION` line | check the file; do not edit it, report it |
| hangs | `pip install` or an AWS call waiting on network | Ctrl-C, check network/VPN, retry |

## Step 3 - Read the per-target match status

```bash
grep -A 10 '\[RESULT\] Target match status:' .state/eb-capacity/report.log
```

**Expected:** six lines, one per target (`swr-dev`, `novai-dev`, `swr-test`, `novai-test`,
`swr-prod`, `novai-prod`).

| Line pattern | Meaning | What to do |
| --- | --- | --- |
| `matched: <name>[, <name> ...]` | one or more environments in that target's account matched its brand/tier pattern, or a confirmed alias (`novai-dev`'s `cat-dev`) | normal; more than one name means the pattern matched broadly - compare them by eye |
| text naming `--profile <name>` (an SSO or AWS error) | access problem for that profile | run `aws sso login --profile <name>`, then repeat from step 2 |
| `not matched - no environments found in <profile> (<region>)` | the account was reached but has zero EB environments in that region | step 4 checks whether the region is the cause before trusting this as a real negative |
| `not matched - environments found in <profile> (<region>): <names>` | the account has environments, but none matched this target's brand/tier pattern | compare the listed names by eye; the real one may not follow the expected naming pattern |

## Step 4 - Region-miss check

`--region` overrides `aws-profiles.conf`'s region for one run, for every target, without
changing the file. Run the report a second time with it set to the region named in
`swr-test`'s SSO root account email, and compare step 3's line for `swr-test` between the two
runs.

```bash
mkdir -p .state/eb-capacity && chmod 700 .state/eb-capacity
./cloud-eb-capacity.sh --region us-east-1 > .state/eb-capacity/report-us-east-1.json 2> .state/eb-capacity/report-us-east-1.log
chmod 600 .state/eb-capacity/report-us-east-1.json .state/eb-capacity/report-us-east-1.log
grep -A 10 '\[RESULT\] Target match status:' .state/eb-capacity/report-us-east-1.log
```

**Expected:** every line still names the profile and the region actually used for that run
(`us-east-1` here), since the override applies to every target, not only `swr-test`.

| Result | Meaning | What to do |
| --- | --- | --- |
| `swr-test` matches here but reported "no environments found in swr-test (us-west-2)" in step 3 | region miss, not a real negative | report it; do not change `aws-profiles.conf` yourself |
| `swr-test` still reports "no environments found in swr-test (us-east-1)" | the account has no EB environment in either region checked, or the role lacks `elasticbeanstalk:Describe*` | compare against `aws-profiles-setup.sh`'s own role/S3 summary for `swr-test`; report either way |
| a target that matched in step 3 now reports "no environments found" under `--region us-east-1` | expected - that target's real environment is in `us-west-2`, not evidence of a problem | no action; this just confirms the override moved every target, not only `swr-test` |

## Step 5 - Check the full JSON report

```bash
cat .state/eb-capacity/report.json
```

**Expected:** valid JSON with top-level keys `accounts`, `environments`, `matched`,
`unmatched`. Every one of the six targets appears exactly once, either under `matched` or
`unmatched`, or with an `"error"` key.

## Step 6 - Check the test environment's load balancer idle timeout

`cloud-eb-capacity.py` reports each environment's load balancer idle timeout in seconds,
alongside the existing Auto Scaling data. A report saved before this column existed has no
`lb_idle_timeout_s`/`lb_idle_timeout_error` field; re-run step 2 first if so.

```bash
grep -A 10 'Every reachable EB environment' .state/eb-capacity/report.log
```

**Expected:** `swr-test` and `novai-test` (the two test-tier targets) both show `behind LB` =
`yes` and a number under `idle timeout(s)`.

| Result | Meaning | What to do |
| --- | --- | --- |
| `idle timeout(s)` is below 90 | a slow request (about 90s: 30s wait + 30s search + 30s retry) can outlive the load balancer's idle timeout | lower `WELD_STATS_QUEUE_WAIT_TIMEOUT_MS` to about 15000 (15s), per the PR comment's own suggested fix |
| `idle timeout(s)` is 90 or higher | the load balancer will not time out before the worst case completes | no timeout-related change needed |
| `behind LB` is `no` and `idle timeout(s)` is `-` | this environment has no load balancer | not expected for `swr-test`/`novai-test`; report it |
| `idle timeout(s)` names an error (for example `AccessDenied`) | the profile's role cannot read ELB/ALB attributes | compare against the role list in `aws-profiles.conf`; report it - this needs a permission change, not a code change |

## Step 7 - Results log

Fill one line per step when you run it.

| Step | Date | Result (ok / differs) | Note |
| --- | --- | --- | --- |
| 1 |  |  |  |
| 2 |  |  |  |
| 3 |  |  |  |
| 4 |  |  |  |
| 5 |  |  |  |
| 6 |  |  |  |

## Not decided here

Whether to add a per-target region override to `aws-profiles.conf` is not decided by this
document. This document checks whether the single-region design masks a real environment for
`swr-test`.

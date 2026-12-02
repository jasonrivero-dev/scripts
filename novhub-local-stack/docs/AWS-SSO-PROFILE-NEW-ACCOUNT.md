# Create an AWS CLI profile for another AWS account (SSO)

This document creates a named AWS CLI profile for one account in the organization's
IAM Identity Center (SSO), and proves it works with read-only calls. The worked example
creates `novarc-artifacts`, a profile for the **dev stage account (059112178074)**, which
owns the S3 bucket `novarc-artifacts`.

One profile belongs to one account and one role. A profile name is a label. It must be
spelled identically in every `--profile` flag and in `cloud-env.env`.

Follow the steps in order. If a result differs from **Expected**, use the Troubleshooting
table at the end, or stop and report the step number and the exact output.

## What you need

- AWS CLI version 2.
- A user in IAM Identity Center with a role assigned in the target account.
- The SSO start URL and SSO region, which every existing profile in `~/.aws/config`
  already uses:

  ```text
  SSO start URL: https://d-9267522413.awsapps.com/start/#
  SSO region:    us-west-2
  ```

No secret is typed or stored by this document. The CLI keeps its SSO token in its own
cache directory.

## Step 1 — Set the names

```bash
PROFILE=novarc-artifacts
REGION=us-west-2
```

**Expected:** no output. Use the same shell for every step.

## Step 2 — Check the CLI version

```bash
aws --version
```

**Expected:** a line starting `aws-cli/2.`. If it starts with `aws-cli/1.` or the command
is not found, stop.

## Step 3 — Check whether the profile already exists

```bash
aws configure list-profiles | grep -qx "$PROFILE" && echo "already exists: $PROFILE" || echo "missing: $PROFILE"
```

**Expected:** `already exists: novarc-artifacts` (skip to Step 5) or
`missing: novarc-artifacts` (continue).

## Step 4 — Create the profile

```bash
aws configure sso --profile "$PROFILE"
```

Answer the prompts as in this table:

| Prompt | Answer |
|---|---|
| SSO session name (Recommended) | Leave empty, press Enter |
| SSO start URL | `https://d-9267522413.awsapps.com/start/#` |
| SSO region | `us-west-2` |
| Account list ("There are N AWS accounts available to you") | Arrow to `dev stage account ... (059112178074)`, press Enter |
| Role list | The role you need in that account, for example `AdministratorAccess`. Prefer the narrowest role that can list the bucket |
| Default client Region | `us-west-2` |
| CLI default output format | `json` |
| Profile name | Already filled from `--profile` |

A browser opens during the prompts. Sign in and approve the request.

**Expected:** the CLI prints how to use the profile, with `--profile novarc-artifacts`. The
warning `Configuring using legacy format (e.g. without an SSO session)` is expected, because
the existing profiles use the same format.

## Step 5 — Log in

Run the check first. Run the login only if the check fails.

```bash
aws sts get-caller-identity --profile "$PROFILE" --query Arn --output text
```

If it prints an ARN, the login is current. Skip the next command.

If it reports an expired or missing SSO session, run:

```bash
aws sso login --profile "$PROFILE"
```

**Expected:** a browser opens and the CLI prints `Successfully logged into Start URL`. If no
browser opens, add `--no-browser` and open the printed address and code in any browser.

## Step 6 — Verify the account and role

```bash
aws sts get-caller-identity --profile "$PROFILE" --query Arn --output text
```

**Expected:** one ARN with the target account and the chosen role, for the example:

```text
arn:aws:sts::059112178074:assumed-role/AWSReservedSSO_AdministratorAccess_<hash>/<your user>
```

If the account number differs, stop. The wrong account was selected in Step 4. Remove the
profile block from `~/.aws/config` and repeat from Step 3.

## Step 7 — Test a read-only call

```bash
aws s3api list-objects-v2 --bucket novarc-artifacts --delimiter / --max-items 5 --profile "$PROFILE" --region "$REGION" --query 'CommonPrefixes[].Prefix' --output text
```

**Expected:** up to five folder names, for example `3rd/ ai_nn/ ai_nn_test/ ai_nn_tig/ ai_nn/`
(names vary). This call writes nothing.

## Check the permissions of the AWS directory

```bash
stat -c '%a %n' ~/.aws
```

**Expected:** `700 /home/<user>/.aws`. If it prints another mode, run `chmod 700 ~/.aws`.

## Cleanup

Nothing needs removing. To end the login now:

```bash
aws sso logout --profile "$PROFILE"
```

To delete the profile, remove its `[profile novarc-artifacts]` block from `~/.aws/config`.

## Troubleshooting

| Output | Meaning | Action |
|---|---|---|
| The target account is not in the account list | Your user has no assignment there, or the account is behind another sign-in page | Ask the IAM Identity Center administrator to assign your user and a role to the account |
| `AccessDenied ... no resource-based policy allows s3:ListBucket` | The profile is in a different account than the bucket owner | Repeat Step 4 and select the account that owns the bucket |
| `AccessDenied ... no identity-based policy allows s3:ListBucket` | The role has no S3 list permission in the owning account | Choose a role with `s3:ListBucket` on the bucket |
| `PermanentRedirect` or a message naming another region | The bucket is in another region | Set `REGION` to the region the message names |
| `The SSO session associated with this profile has expired` | The login timed out | Run the login command in Step 5 |
| `NoSuchBucket` | The bucket name is wrong | Correct the name; do not guess another |
| `Could not connect to the endpoint URL` | No network or the region is wrong | Check the network and `REGION` |

# HUB-111: compare S3 bundle definitions with installed packages

This runbook inspects, read-only, the two S3 places that hold bundle information and
compares them with the packages installed on a robot. Its result is a mapping rule between
dpkg package names and S3 file names, and a list of bundles that exist on a robot but not in
S3.

Every command only lists or reads. Nothing writes, copies or deletes. The owner runs every
live AWS command.

## Contents

| Part | Question it answers | Steps |
| --- | --- | --- |
| 1. Artifacts bucket | What bundle versions and files does S3 define? | 1.1 to 1.9 |
| 2. Robot upload bucket | What does a robot upload, and under which key? | 2.1 to 2.5 |
| 3. Robot installed state | Which bundles and packages does a robot run? | 3.1 to 3.3 |
| 4. Matching | Does each installed bundle exist in S3, component by component? | 4.1 to 4.2 |
| Reference | Known layout, naming rules, worked example | |
| Results log | Where to record each step's result | |
| Not yet established | Open facts | |

## How to use this document

- Run the steps of a part in order, in one terminal.
- Each part starts with one variable block. Set it once; every later step uses only those
  variables. To inspect something else, change the variable and run the step again.
- After each step compare the output with **Expected**. If it differs, stop and note the step
  number and the exact output in the Results log.
- No secret is printed or typed in any step.

## Prerequisites

- AWS CLI version 2.
- Profile `novarc-artifacts` for the dev stage account (059112178074), created with
  [AWS-SSO-PROFILE-NEW-ACCOUNT.md](./AWS-SSO-PROFILE-NEW-ACCOUNT.md). It reads the artifacts
  bucket.
- Profile `novai-dev` for the NovAI dev account (905418409424). It reads the robot upload
  bucket.
- For Part 3: SSH access as user `novarc` to a robot (VPN, password prompt by ssh).

## Part 1 — The artifacts bucket

### Part 1 variables

```bash
PROFILE=novarc-artifacts
REGION=us-west-2
BUCKET=novarc-artifacts
FOLDER=novarc-bundle
VERSION=7.1.35
PLATFORM=ubuntu_22.04
```

### Step 1.1 — Log in if the session expired

Run the check in Step 1.2 first. Run this only if it reports an expired or missing session.

```bash
aws sso login --profile "$PROFILE"
```

**Expected:** a browser opens and the CLI prints `Successfully logged into Start URL`. With no
browser, add `--no-browser` and open the printed address and code in any browser.

### Step 1.2 — Confirm the account

```bash
aws sts get-caller-identity --profile "$PROFILE" --query Arn --output text
```

**Expected:** one ARN containing account `059112178074` and `AWSReservedSSO_`.

### Step 1.3 — List the top-level folders

```bash
aws s3api list-objects-v2 --bucket "$BUCKET" --delimiter / --profile "$PROFILE" --region "$REGION" --query 'CommonPrefixes[].Prefix' --output text
```

**Expected:** about 86 folder names on one line, separated by tabs. They include the bundle
folders `novarc-bundle/`, `novarc-bundle-tig/`, `novarc-bundle-tigmig/`, `novarc-bundle-oem/`,
`novarc-bundle-oem-archived/` and `novarc-bundle-infrastructure/`, and component folders such
as `ghost/`, `luna/`, `celeste/`, `hermit/`. A file at the bucket root (the logo image) is not
a folder and is not listed.

### Step 1.4 — Count the versions in every bundle folder

```bash
for F in novarc-bundle novarc-bundle-tig novarc-bundle-tigmig novarc-bundle-oem novarc-bundle-oem-archived novarc-bundle-infrastructure; do
  echo "$F: $(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$F/" --delimiter / --profile "$PROFILE" --region "$REGION" --query 'length(CommonPrefixes)' --output text) versions"
done
```

**Expected:** six lines, each `<folder>: <number> versions`. `None` means the folder has no
version folders.

### Step 1.5 — List the versions of one bundle folder

```bash
aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$FOLDER/" --delimiter / --profile "$PROFILE" --region "$REGION" --query 'CommonPrefixes[].Prefix' --output text
```

**Expected:** version folders such as `novarc-bundle/7.1.35/`. The order is alphabetical, not
numeric (`7.1.9/` sorts after `7.1.35/`).

### Step 1.6 — Find which bundle folders contain a version

Set `VERSION` to the bundle version to look for, then run:

```bash
VERSION=8.0.3-rc2
for F in novarc-bundle novarc-bundle-tig novarc-bundle-tigmig novarc-bundle-oem novarc-bundle-oem-archived novarc-bundle-infrastructure; do
  echo "$F/$VERSION: $(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$F/$VERSION/" --max-keys 1 --profile "$PROFILE" --region "$REGION" --query KeyCount --output text)"
done
```

**Expected:** six lines. `1` means the folder has at least one object under that version,
`0` means none. A line of `None` means the call returned no count; record it. If every line
is `0`, the version is not in the artifacts bucket under any bundle folder.

### Step 1.7 — List the platforms of one version

```bash
VERSION=7.1.35
aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$FOLDER/$VERSION/" --delimiter / --profile "$PROFILE" --region "$REGION" --query 'CommonPrefixes[].Prefix' --output text
```

**Expected:** a platform folder, for example `novarc-bundle/7.1.35/ubuntu_22.04/`.

### Step 1.8 — List the files of one version and platform

```bash
aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$FOLDER/$VERSION/$PLATFORM/" --profile "$PROFILE" --region "$REGION" --query 'Contents[].[Key,Size,LastModified]' --output text
```

**Expected:** one line per file. Each is a `.deb` named
`<component>-<platform>-x64-<version>.deb`, for example
`hermit-ubuntu_22.04-x64-7.1.4.20318.deb`. Note any file that is not a `.deb` (release
notes, SBOM or other).

### Step 1.9 — Check one component folder

```bash
COMPONENT=ghost
aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$COMPONENT/" --delimiter / --profile "$PROFILE" --region "$REGION" --query 'CommonPrefixes[].Prefix' --output text
```

**Expected:** platform folders, for example `ghost/ubuntu_22.04/ ghost/win_10/`. A component
folder lists every build of that component, so it is not a bundle definition.

## Part 2 — The robot upload bucket

The bucket below is the value NovApi uses as its robot-data bucket (`DEV_S3_BUCKET_NAME` in
`cloud-env.env`). That robots upload to it is not yet confirmed.

### Part 2 variables

```bash
PROFILE=novai-dev
REGION=us-west-2
BUCKET=novarc-data-us-west-2-cat-dev
ROBOT_PREFIX=1555
```

### Step 2.1 — Log in and confirm the account

```bash
aws sso login --profile "$PROFILE"
aws sts get-caller-identity --profile "$PROFILE" --query Arn --output text
```

**Expected:** an ARN containing account `905418409424`. Skip the first command if the
session is current.

### Step 2.2 — List a bounded set of top-level prefixes

```bash
aws s3api list-objects-v2 --bucket "$BUCKET" --delimiter / --max-items 20 --profile "$PROFILE" --region "$REGION" --query 'CommonPrefixes[].Prefix' --output text
```

**Expected:** up to 20 prefixes. Note their style: a numeric robot id such as `1555/`, or a
name such as `SWR-8101/`. Set `ROBOT_PREFIX` to one of them (without the trailing `/`). If
the call prints `AccessDenied`, the bucket is in another account. Record the message.

### Step 2.3 — List the categories under one robot

```bash
aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$ROBOT_PREFIX/" --delimiter / --max-items 50 --profile "$PROFILE" --region "$REGION" --query 'CommonPrefixes[].Prefix' --output text
```

**Expected:** category folders, for example `1555/NovHealth/`.

### Step 2.4 — List the installed-state files of one robot

The reported upload mechanism for the installed-package report is a sync request JSON in
`/var/opt/novarc/ghost/NovHealth/ghost/` on the robot plus the file, category `NovHealth`,
S3 key `<robot prefix>/NovHealth/<file>`. This is a report from the NovAI upload owner and
is not verified here.

```bash
aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$ROBOT_PREFIX/NovHealth/" --max-items 50 --profile "$PROFILE" --region "$REGION" --query 'Contents[].[Key,Size,LastModified]' --output text
```

**Expected:** zero or more files. Zero files means the robot has not uploaded a package
report. Record the file names.

### Step 2.5 — Check whether the robot's own prefix confirms the bucket

Record whether the robot id you expect appears among the prefixes of Step 2.2. If it does
not, the bucket is not the robot upload bucket, and Part 2 must be repeated with the right
bucket.

## Part 3 — The installed state of one robot

### Part 3 variables

```bash
ROBOT_HOST=swr-8101.example.net
OUT=.state/robot-dpkg-novarc.tsv
```

Set `ROBOT_HOST` to the robot's hostname or address. Run from `novhub-local-stack/`.

### Step 3.1 — Check that the account can run the collection

```bash
../tools/robot-sync-check/check-sync-account.sh "$ROBOT_HOST"
```

**Expected:** `PASS` lines for checks 1 to 5 and an exit status of 0. ssh asks for the
`novarc` password once. If any check prints `FAIL`, stop and record it.

### Step 3.2 — Save the package list from the robot

```bash
ssh "novarc@$ROBOT_HOST" "dpkg-query -W -f='\${db:Status-Abbrev}\t\${Package}\t\${Version}\t\${Depends}\n' 'novarc-*'" > "$OUT"
```

**Expected:** ssh asks for the password, then the command returns with no output on screen.
The file `$OUT` holds one tab-separated line per package.

### Step 3.3 — List the installed bundles

```bash
awk -F'\t' '$1 ~ /^ii/ && $2 ~ /^novarc-bundle-/ {print $2 "\t" $3}' "$OUT"
```

**Expected:** one line per installed bundle with its version, for example
`novarc-bundle-mig-8` followed by a tab and `8.0.3-rc2`. Status `ii` means installed.

## Part 4 — Match the two

### Step 4.1 — Take each installed bundle's components

For one bundle from Step 3.3, list its `Depends` pairs:

```bash
BUNDLE=novarc-bundle-infrastructure
awk -F'\t' -v b="$BUNDLE" '$2 == b {print $4}' "$OUT" | tr ',' '\n' | sed 's/^ *//'
```

**Expected:** one `name (= version)` pair per line. A pair can name a non-novarc package, for
example `touch-screen-settings`.

### Step 4.2 — Compare with S3

Apply the rules in Reference, then for each bundle:

1. Run Step 1.6 with the bundle's version. If every folder returns `0`, record the bundle as
   "version not in S3".
2. If a folder returns `1`, run Steps 1.7 and 1.8 on it and compare the `.deb` file set with
   the Depends pairs.
3. Record each component as present, missing in S3, or different version in S3.

## Reference

### Name rule

An S3 file name part equals the dpkg package name with the prefix `novarc-` removed and each
`-` replaced by `_`.

| dpkg package | S3 name part |
| --- | --- |
| `novarc-ai-nn` | `ai_nn` |
| `novarc-cameranode-mig` | `cameranode_mig` |
| `novarc-file-cleaner-swr` | `file_cleaner_swr` |
| `novarc-weldsessionmanager-swr` | `weldsessionmanager_swr` |

Folder names at the bucket root follow no rule that holds for every component (both
`desktop_integration/` and `desktop-integration/` exist, and `gnome-package/` has no obvious
dpkg name). Match on the file name, not the folder.

### Version rule

A dpkg revision separated by a dash appears with a dot in the S3 file name: `1.4.2-20241` in
dpkg and `1.4.2.20241` in S3 for `weldsessionmanager`. This is observed for one package.
Compare both forms until it is confirmed for all.

### Layout of the artifacts bucket

- Bundle folders: `<bundle folder>/<version>/<platform>/<component>-<platform>-x64-<version>.deb`.
  Platform folder seen: `ubuntu_22.04`.
- Component folders hold every build of one component, for example
  `ghost/ubuntu_22.04/ghost-ubuntu_22.04-x64-6.1.4.100197.deb`, in flat lists of hundreds of
  files (`ghost/ubuntu_22.04/` lists 324 objects over more than one page). Files named
  `ghost-ubuntu_24.04-...` also appear inside the `ubuntu_22.04/` folder.
- `3rd/` holds loose third-party files (Baumer, cudnn, libtorch, opencv, Vimba,
  `Touch_Screen_Settings_v3.0.0.zip`), not a bundle.
- `legacy-sboms/` holds per-bundle folders named `mig-<version>`, `tig-<version>` and
  `windows-image` for old versions. It is not the SBOM and release-notes location for new
  bundles.
- The bucket holds `aptly_server_config/` and `apt_repo_proxy/` folders.

### Worked example, robot SWR-8101

| Installed bundle | Version | Depends (all names carry the prefix `novarc-` except `touch-screen-settings`) |
| --- | --- | --- |
| `novarc-bundle-mig-8` | 8.0.3-rc2 | ai-nn 5.1.0, cameranode 1.3.4.25248, cameranode-mig 1.3.4.25248, celeste 2.2.1.32403, desktop-integration-swr 0.1.0.29, file-cleaner 1.2.0-92, file-cleaner-swr 1.2.0-92, ghost 4.2.0.0, hermit 6.4.0.215, luna 1.5.1.20456, odium-pm 1.0.0.218, pgsql 11.1-4, plc-node 1.0.2.1134, weldsessionmanager 1.4.2-20241, weldsessionmanager-swr 1.4.2-20241 |
| `novarc-bundle-3rd` | 1.1.0-rc5 | gnome-configuration 1.1.1, teamviewerqs 1.0.3, touch-screen-settings 3.0.0-1 |
| `novarc-bundle-infrastructure` | 1.4.0-rc1 | novapt-gui 1.0.0-15015, novapt 1.2.3.15040, patch-client 2.2.0.56, system-health 1.0.0.15117 |

## Results log

Record each step's outcome here.

| Step | Result | Matches Expected |
| --- | --- | --- |
| 1.2 | profile `novarc-artifacts` accepted | yes |
| 1.3 | top-level folder list returned (bundle folders and component folders present) | yes |
| 1.4 | | |
| 1.6 (8.0.3-rc2) | | |
| 1.6 (1.4.0-rc1) | | |
| 2.2 | | |
| 3.1 | | |

## Not yet established

- The location of `novarc-bundle-mig-8` 8.0.3-rc2, `novarc-bundle-infrastructure` 1.4.0-rc1
  and `novarc-bundle-3rd` 1.1.0-rc5. In the listings used for this document,
  `novarc-bundle/` has versions up to `7.1.35` and no `8.x`, `novarc-bundle-infrastructure/`
  has only `1.0.0-rc1` and `1.0.0-rc2`, and no folder holds a `novarc-bundle-3rd` bundle.
  Step 1.6 settles this for each version.
- Whether `novarc-bundle-oem/` and `novarc-bundle-tigmig/` hold an `8.x` version
  (`novarc-bundle-tigmig/` listed `6.0` to `7.0.1`; the `novarc-bundle-oem/` listing was cut
  off at `7.2.4`). Step 1.4 and Step 1.5 settle this.
- Where release notes and SBOMs are stored for new bundle versions.
- Whether `novarc-data-us-west-2-cat-dev` is the bucket robots upload to, and the style of
  the robot prefix (Steps 2.2 to 2.5).

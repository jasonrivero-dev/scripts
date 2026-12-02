# HUB-111 S3 and DynamoDB discovery: findings and the commands that produced them

This file is the evidence trail. Each section gives one command that produced a result, why it
was run, and what it showed. The procedure for running the scripts is in
`HUB-111-S3-DISCOVERY-HOWTO.md`. All commands run from `novhub-local-stack/`.

Objects fetched with `get` are saved under `.state/s3-discovery/get/<bucket>/<key>`.

## Contents

| Part | Topic |
| --- | --- |
| Setup | profiles, accounts, buckets |
| Repositories and artifact buckets | top-level layout of the apt and bundle buckets |
| Robot data | `software_version.json` of two robots |
| DynamoDB | the three package tables |
| Bundle folders | bundle status, bundle manager, one bundle version |
| apt repository | index location |
| Fetched objects | bundle status, robot data, bundle definition, Packages index |
| Reading the index | the bundle entry of `novarc-bundle-mig-8` |

## Setup

### 1. Create or verify the profiles

```bash
./aws-profiles-setup.sh
```

Purpose: one SSO session and one profile per account, one browser approval.

Finding: the profile `ota3-dev` belongs to account 778068857739 and the profile `ota3-prod` to
account 130361465534.

### 2. Check each profile reaches its account

```bash
./s3-discover.sh accounts
```

Purpose: compare the account id of each profile with the table.

Finding: each profile row shows `ok` when its login is current and the account id equals the one in
`aws-profiles.conf`.

### 3. List the buckets of every account

```bash
./s3-discover.sh buckets
```

Purpose: find which buckets hold bundle, repository and robot data.

Finding:

- Profile `ota3-dev` lists `novarc-artifacts-ota3-dev` and `novarc-repo-unstable-dev`.
- Profile `ota3-prod` lists `novarc-artifacts-ota3-prod` and `novarc-repo-stable-prod`.
- Robot data buckets are named `novarc-data-us-west-2-<product>-<environment>`. The list contains
  `-swr-test`, `-swr-staging`, `-novai-test`, `-novai-prod`, `-cat-prod` and `-cat-dev`, and
  `novarc-data-us-west-2-dev` in the dev stage account.
- The dev stage account (profile `novarc-artifacts`) lists the bucket `novarc-artifacts`.
- Profile `swr-prod` lists no buckets.
- The list is saved in `.state/s3-discovery/buckets.tsv`.

## Repositories and artifact buckets

### 4. Top level of the unstable apt repository

```bash
./s3-discover.sh prefixes --profile ota3-dev --bucket novarc-repo-unstable-dev
```

Purpose: see how the repository bucket is organised.

Finding: the bucket has the folders `dev/` and `test/`.

### 5. Top level of the stable apt repository

```bash
./s3-discover.sh prefixes --profile ota3-prod --bucket novarc-repo-stable-prod
```

Purpose: see how the stable repository bucket is organised.

Finding: the bucket has the folders `prod/` and `staging/`.

### 6. Top level of the OTA3 dev artifacts bucket

```bash
./s3-discover.sh prefixes --profile ota3-dev --bucket novarc-artifacts-ota3-dev
```

Purpose: find where bundle definitions and bundle state live.

Finding: the bucket has the folders `apt_client_config/`, `apt_repo_proxy/`,
`aptly_server_config/`, `bootstrap-scripts/`, `bundle-status/`, `bundle_manager/`,
`luna-db-module/` and many `novarc-bundle-*/` folders, among them `novarc-bundle-mig-8`,
`novarc-bundle-mig-7`, `novarc-bundle-tig-8`, `novarc-bundle-tig-7`, `novarc-bundle-tigmig-7`,
`novarc-bundle-novai-7-miller`, `novarc-bundle-novai-8-miller`, `novarc-bundle-3rd` and
`novarc-bundle-infrastructure`.

### 7. Top level of the OTA3 prod artifacts bucket

```bash
./s3-discover.sh prefixes --profile ota3-prod --bucket novarc-artifacts-ota3-prod
```

Purpose: compare the prod bucket with the dev bucket.

Finding: the bucket has the folders `apt_client_config`, `apt_repo_proxy`, `aptly_server_config`,
`bootstrap-scripts`, `bundle-status`, `bundle_manager`, `misc`, `novarc-bundle-3rd`,
`novarc-bundle-infrastructure`, `novarc-bundle-novai-7-miller`, `novarc-bundle-oem` and
`novarc-bundle-tig-8`.

## Robot data

### 8. Robot folders in the SWR test data bucket

```bash
./s3-discover.sh prefixes --profile swr-test --bucket novarc-data-us-west-2-swr-test --robot SWR-9004
```

Purpose: see the folders under one robot prefix and the objects in its `NovHealth/` folder.

Finding: the robot prefix is the robot name as stored (`SWR-9004`). The `NovHealth/` listing is cut
at the display limit, and `software_version.json` sorts after the `log*` files.

### 9. Robot folders in the NovAI test data bucket

```bash
./s3-discover.sh prefixes --profile novai-test --bucket novarc-data-us-west-2-novai-test --robot NovAI-1555
```

Purpose: the same view for a NovAI robot.

Finding: the robot prefix is `NovAI-1555`. The `NovHealth/` listing is cut at the display limit.

### 10. Find `software_version.json` of the SWR robot

```bash
./s3-discover.sh prefixes --profile swr-test --bucket novarc-data-us-west-2-swr-test --robot SWR-9004 --name-contains software_version
```

Purpose: find one file by name while the listing pages through the folder.

Finding: `SWR-9004/NovHealth/software_version.json` exists and has 22050 bytes.

### 11. Find `software_version.json` of the NovAI robot

```bash
./s3-discover.sh prefixes --profile novai-test --bucket novarc-data-us-west-2-novai-test --robot NovAI-1555 --name-contains software_version
```

Purpose: the same search for the NovAI robot.

Finding: `NovAI-1555/NovHealth/software_version.json` exists and has 1693 bytes.

## DynamoDB

### 12. Describe and sample the three package tables

```bash
./s3-discover.sh dynamo
```

Purpose: learn the key schema, the item count and the record fields of each table.

Finding:

- `latest-main-branches` has the key `repo-name` (HASH) and `revision` (RANGE), 924 items.
- `infrastructure-software` has the key `repo-name` (HASH) and `revision` (RANGE), 68 items.
- `utility-software` has the key `software-name` (HASH) and `revision` (RANGE), 6 items.
- The RANGE key allows several records per name. The sample of `latest-main-branches` holds `gost`
  with revisions 0, 142, 143, 145 and 146. The sample of `infrastructure-software` holds
  `novapt-gui` with revisions 13, 14 and 15. The sample of `utility-software` holds `teamviewerqs`
  with revisions 0 and 9.
- `latest-main-branches` and `infrastructure-software` records have `author`, `branch`, `commit_sha`,
  `filename`, `repo-name`, `revision`, `s3_uri`, `utc` and `version`. `latest-main-branches` records
  also have `extra_packages`. `utility-software` records have `creator`, `filename`, `revision`,
  `s3_uri`, `software-name`, `utc` and `version`.
- The `s3_uri` values point into the bucket `novarc-artifacts`, for example
  `s3://novarc-artifacts/novapt_gui/ubuntu_22.04/novapt_gui-ubuntu_22.04-x64-1.0.0.15013.deb`.
- The `repo-name` `gost` has the `s3_uri` folder `ghost`. One `filename` starts with `packages/`
  and its `s3_uri` contains a double slash.

## Bundle folders

### 13. Bundle status, bundle manager and one bundle folder in both OTA3 buckets

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-artifacts-ota3-dev --prefix bundle-status/ --prefix bundle_manager/ --prefix novarc-bundle-mig-8/ --delimiter
./s3-discover.sh list --profile ota3-prod --bucket novarc-artifacts-ota3-prod --prefix bundle-status/ --prefix bundle_manager/ --prefix novarc-bundle-mig-8/ --delimiter
```

Purpose: see what each folder holds in dev and in prod.

Finding:

- `bundle-status/` holds one small JSON file per bundle version, named
  `<bundle>_<version>.json`, for example `novarc-bundle-mig-8_8.0.0-rc1.json`, 230 to 500 bytes.
- `novarc-bundle-mig-8/` in the dev bucket has the version folders `8.0.0-rc1` to `8.0.3-rc2`.
- `bundle_manager/` has the folders `ubuntu_22.04` and `ubuntu_24.04`.

### 14. Folders of the unstable apt repository

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-repo-unstable-dev --prefix dev/ --prefix test/ --delimiter
```

Purpose: see the layout inside each repository folder.

Finding: `dev/` and `test/` each hold `dists/` and `pool/`.

### 15. Files of one bundle version

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-artifacts-ota3-dev --prefix "novarc-bundle-mig-8/8.0.3-rc2/" --depth 2
```

Purpose: see which files describe one bundle version.

Finding: the key `novarc-bundle-mig-8/8.0.3-rc2/ubuntu_22.04/bundle.toml` exists.

## apt repository

### 16. Distribution folders of the dev repository

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-repo-unstable-dev --prefix "dev/dists/" --delimiter
```

Purpose: find the distribution folder.

Finding: the folder `dev/dists/jammy/` exists.

### 17. Find the Packages index

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-repo-unstable-dev --prefix "dev/dists/" --name-contains Packages
```

Purpose: find the index file without knowing the folder layout.

Finding: the index of the dev repository has the key
`dev/dists/jammy/main/binary-amd64/Packages`.

## Fetched objects

### 18. Bundle status files

```bash
./s3-discover.sh get --profile ota3-dev --bucket novarc-artifacts-ota3-dev --key "bundle-status/novarc-bundle-mig-8_8.0.0-rc2.json" --key "bundle-status/novarc-bundle-infrastructure_1.4.0-rc1.json"
```

Purpose: read the content of two status files.

Finding:

- A status file is a JSON object with `status`, `name`, `version`, `toml`, `commit`, `run_url`,
  `updated_at` and `error`.
- `novarc-bundle-mig-8_8.0.0-rc2.json` has `status` `published`, `toml` `bundles-unstable/mig-8.toml`
  and `error` null.
- `novarc-bundle-infrastructure_1.4.0-rc1.json` has `status` `failed` and `error`
  `validate: 1 package(s) missing from s3://novarc-artifacts`.
- `run_url` points to a GitHub Actions run of the repository `Novarc-Software/bundles`.

### 19. Software version files of two robots

```bash
./s3-discover.sh get --profile swr-test --bucket novarc-data-us-west-2-swr-test --key "SWR-9004/NovHealth/software_version.json"
./s3-discover.sh get --profile novai-test --bucket novarc-data-us-west-2-novai-test --key "NovAI-1555/NovHealth/software_version.json"
```

Purpose: read the installed-software record each robot uploads.

Finding:

- Each file is a JSON array of objects with `name`, `version`, `publisher` and `install_date`.
- `SWR-9004` has 159 entries, for example `Windows 10 IoT Enterprise LTSC 2021` and `Google Chrome`.
- `NovAI-1555` has 15 entries named by component, for example `luna` 1.5.1.20336,
  `file_cleaner_novai` 1.1.1.68, `ai_nn` 5.1.0, `hermit` 7.1.4.20198 and `pgsql` 11.1-4.
- Neither file contains the word `bundle`.
- `install_date` is an integer in one entry (`1716915041`) and a string in others (`"20240925"`).

### 20. Bundle definition

```bash
./s3-discover.sh get --profile ota3-dev --bucket novarc-artifacts-ota3-dev --key "novarc-bundle-mig-8/8.0.3-rc2/ubuntu_22.04/bundle.toml"
```

Purpose: read what one bundle version contains.

Finding:

- `bundle.toml` has a `[bundle]` table with `name`, `display_name`, `type`, `version`, `platform`,
  `arch` and `packages`.
- `novarc-bundle-mig-8` 8.0.3-rc2 has `display_name` `NV-SWR-MIG-8.0.3`, `type` `named-bundle`,
  `platform` `ubuntu_22.04`, `arch` `x64`.
- It lists 15 packages, each with `name` and `version`. Some have `extends`, for example
  `cameranode_mig` extends `cameranode`.
- Package names use underscores (`ai_nn`, `file_cleaner`, `odium_pm`). The same packages appear in
  the Packages index as `novarc-ai-nn`, `novarc-file-cleaner` and `novarc-odium-pm`.

### 21. Packages index of the dev repository

```bash
./s3-discover.sh get --profile ota3-dev --bucket novarc-repo-unstable-dev --key "dev/dists/jammy/main/binary-amd64/Packages"
```

Purpose: read which bundle packages the repository publishes.

Finding:

- The index has 503 `Package:` entries. 148 of them are `novarc-bundle-*` entries, with 33 distinct
  bundle names.
- A bundle name appears once per version. `novarc-bundle-novai-7-miller` has 42 versions.
- An entry has `Package`, `Version`, `Depends`, `Filename`, `Size` and checksums. `Depends` lists
  the components as `name (= version)`.

## Reading the index

### 22. Entry of `novarc-bundle-mig-8`

```bash
grep -A14 '^Package: novarc-bundle-mig-8$' .state/s3-discovery/get/novarc-repo-unstable-dev/dev/dists/jammy/main/binary-amd64/Packages
```

Purpose: read one bundle entry with its dependencies.

Finding:

- Version 8.0.3-rc2 has `Filename`
  `pool/main/n/novarc-bundle-mig-8/novarc_bundle_mig_8-ubuntu_22.04-x64-8.0.3-rc2.deb`.
- Its `Depends` has 15 entries: `novarc-ai-nn (= 5.1.0)`, `novarc-cameranode (= 1.3.4.25248)`,
  `novarc-celeste (= 2.2.1.32403)`, `novarc-ghost (= 4.2.0.0)`, `novarc-luna (= 1.5.1.20456)`,
  `novarc-pgsql (= 11.1-4)` and nine more.
- `novarc-file-cleaner` and `novarc-weldsessionmanager` are written with a dash before the last
  field in `Depends` (`1.2.0-92`, `1.4.2-20241`). `bundle.toml` writes them with a dot
  (`1.2.0.92`, `1.4.2.20241`). The other components use dots in both.
- The same bundle has the earlier version 8.0.3-rc1 in the index, with `novarc-celeste (= 2.2.1.32299)`.

The same listing is produced by `./s3-discover.sh bundles --file <Packages file> --name novarc-bundle-mig-8`.

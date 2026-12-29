# HUB-111 S3 and DynamoDB discovery: how to run it

This document runs the discovery of where bundle and software-version data is stored. It uses
two scripts in `novhub-local-stack/`. Both are read-only against AWS: no object, table or setting is
created or changed. The only local changes are `~/.aws/config` (profile setup) and files in
`novhub-local-stack/.state/s3-discovery/` (listings and objects fetched by `get`).

Run the steps in order, from the `novhub-local-stack` directory. Each step gives the command,
the expected result, and what to do if it differs. Paste the output of every step back to the
coordinator unchanged.

## Contents

| Step | What it does | Command |
| --- | --- | --- |
| 1 | Create or verify one SSO profile per account | `./aws-profiles-setup.sh` |
| 2 | Check each profile reaches its account | `./s3-discover.sh accounts` |
| 3 | List buckets per account and mark the interesting ones | `./s3-discover.sh buckets` |
| 4 | List top-level prefixes of a bucket, and robot folders of data buckets | `./s3-discover.sh prefixes ...` |
| 5 | List any prefix, with a name filter and an explicit truncation message | `./s3-discover.sh list ...` |
| 6 | Download and show objects (JSON, gzip) | `./s3-discover.sh get ...` |
| 7 | Describe and sample the three DynamoDB tables | `./s3-discover.sh dynamo` |
| 8 | Read the bundle entries of a saved Packages index | `./s3-discover.sh bundles ...` |
| 9 | Check the catalog sources: artifacts against the apt index | `./s3-discover.sh catalog-check` |
| 10 | Record results | this document |
| 11 | Inventory the robot data buckets: robots, `NovHealth` objects, formats and samples | `./s3-discover.sh inventory` |

## Before you start

```bash
cd ~/dev/scripts/novhub-local-stack
```

Configuration lives in two files, both without secrets:

| File | Holds |
| --- | --- |
| `aws-profiles.conf` | SSO start URL, SSO region, default region, one line per account: profile name, account id, role names in order of preference |
| `s3-discovery.conf` | bucket-name patterns, keywords, listing bounds (`MAX_PREFIXES`, `MAX_OBJECTS`, `SCAN_MAX_KEYS`), `get` limits (`GET_MAX_BYTES`, `GET_SCREEN_LINES`), named robots, DynamoDB profile and table names |

No script reads ambient environment variables.

## Step 1 - Create or verify the profiles

```bash
./aws-profiles-setup.sh
```

What it does, in the order it prints:

1. Checks that the AWS CLI is version 2.
2. Checks `~/.aws` is mode 700 and `~/.aws/config` is mode 600 and fixes them.
3. Makes one backup of `~/.aws/config` before the first edit, only if something is added.
4. Adds the `[sso-session novarc]` block if missing.
5. Adds one `[profile ...]` block per missing account, with the first role in the table.
6. Logs in once with `aws sso login --sso-session novarc` if a profile check fails.
7. Verifies every profile: the account id equals the table, then a read-only `list-buckets`.
8. Prints a summary table.

Your part: when the browser opens, sign in and approve the request, then return to the
terminal. This happens once for all new profiles. With `--no-browser` the script prints an
address and a code to enter in any browser.

**Expected:** each step prints `created` for what it added or `already ...` for what was
there. Last line `all N profile(s) ok`. Running it a second time prints only `already ...`.

Profiles that already existed (`novai-dev`, `novarc-artifacts`) are only verified and
never rewritten or logged in by the script.

| Summary status | Meaning | What to do |
| --- | --- | --- |
| `ok` | Account id matches the table | Nothing |
| `login needed` | An existing profile has an expired login | Run the `aws sso login --profile NAME` command the script printed, then run the script again |
| `login failed` | The browser approval did not finish | Run the script again and finish the approval |
| `role unavailable (tried A,B)` | None of the listed roles is assigned to you in that account | Ask the IAM Identity Center administrator for a role on that account, or correct the role names in `aws-profiles.conf` |
| `wrong account (got ...)` | The profile points to another account than the table | Report the line; do not edit the profile by hand |
| S3 column `denied` | The role cannot list buckets | Reported only; continue |

To handle only some accounts: `./aws-profiles-setup.sh --only ota3-dev,ota3-prod`.

## Step 2 - Check the accounts

```bash
./s3-discover.sh accounts
```

**Expected:** one row per profile with `ok`. A row `not logged in: ...` means the session
expired: run step 1 again. A row `wrong account (got ...)` means the table and the profile
disagree: report it.

## Step 3 - List buckets

```bash
./s3-discover.sh buckets
```

**Expected:** a table of profile, account, bucket name and mark. Marks:

| Mark | Rule (from `s3-discovery.conf`) |
| --- | --- |
| `MATCH-data` | Name starts with an entry of `DATA_BUCKET_PREFIXES` (default `novarc-data-`) |
| `MATCH-artifacts` | Name equals an entry of `ARTIFACT_BUCKET_NAMES` (default `novarc-artifacts`) |
| `MATCH-keyword` | Name contains an entry of `KEYWORDS` (default `bundle`, `ota`, `artifact`, `software`) |
| `-` | No match |

A profile row `denied or not logged in` is reported and the script continues. The list is
saved to `.state/s3-discovery/buckets.tsv` (mode 600). The exit status is non-zero if any
profile failed.

Paste the full table. The coordinator picks the buckets for step 4.

## Step 4 - List prefixes and robot folders of a bucket

```bash
PROFILE=ota3-dev
BUCKET=novarc-artifacts-ota3-dev
./s3-discover.sh prefixes --profile "$PROFILE" --bucket "$BUCKET"
```

Use a profile and a bucket from the step 3 table. What it prints:

1. The top-level prefixes of the bucket, at most `MAX_PREFIXES` (default 50).
2. Robot probes, only for a data bucket (name starts with `DATA_BUCKET_PREFIXES`) or when you
   pass `--robot`. For other buckets it prints `robot probes skipped`. For each robot
   (`NAMED_ROBOTS`, or each `--robot`): the objects in `<robot>/NovHealth/`, the folders
   directly under `<robot>/`, and one level inside each folder whose name has an entry of
   `FOLDER_KEYWORDS`.

Robot prefixes are case-sensitive, spelled as stored (`SWR-9004`, `NovAI-1555`).

Every listing ends with one status line:

| Line | Meaning |
| --- | --- |
| `complete: N entries (M scanned)` | The listing reached the end |
| `TRUNCATED: stopped at the limit of N entries; more exist ...` | Cut at `MAX_PREFIXES` or `MAX_OBJECTS` (or `--max` in step 5). Raise the limit or narrow the prefix or name |
| `TRUNCATED: scanned N keys (SCAN_MAX_KEYS=N) without reaching the end ...` | A name filter scanned that many keys without finishing. Narrow the prefix |

Never read a truncated listing as "not there".

### Find one file in NovHealth

The name filter is applied while the listing pages through the folder, so a file that sorts
late (such as `software_version.json` after the `log*` files) is still found:

```bash
./s3-discover.sh prefixes --profile swr-test --bucket novarc-data-us-west-2-swr-test --robot SWR-9004 --name-contains software_version
./s3-discover.sh prefixes --profile novai-test --bucket novarc-data-us-west-2-novai-test --robot NovAI-1555 --name-contains software_version
```

**Expected:** under `objects in <robot>/NovHealth/ with name containing 'software_version'`,
either the key with size and last-modified followed by `complete: ...`, or `complete: 0
entries (N scanned)`, which means the file is absent from that folder.

## Step 5 - List any prefix

```bash
./s3-discover.sh list --profile "$PROFILE" --bucket "$BUCKET" --prefix "novarc-bundle-mig-8/" --delimiter
```

Options:

| Option | Effect |
| --- | --- |
| `--prefix X` | Prefix to list. Repeat it to list several prefixes in one run. An empty `""` lists the bucket root |
| `--delimiter` | List one level: `PRE  <folder>` lines for folders, and the keys directly in the prefix. Without it, every key under the prefix is listed, flat |
| `--depth N` | List folders down N levels (implies `--delimiter`). With `--name-contains`, only the shown folders are entered |
| `--max N` | Stop after N entries (default `MAX_OBJECTS`, 200) and print `TRUNCATED` |
| `--name-contains S` | Keep only entries whose name contains S, case-insensitive |

Each key line is: key, size in bytes, last-modified, separated by tabs.

The listings requested by the coordinator, in order. OTA3 dev and prod artifact buckets
(`bundle-status/`, `bundle_manager/`, `novarc-bundle-mig-8/`):

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-artifacts-ota3-dev --prefix bundle-status/ --prefix bundle_manager/ --prefix novarc-bundle-mig-8/ --delimiter
./s3-discover.sh list --profile ota3-prod --bucket novarc-artifacts-ota3-prod --prefix bundle-status/ --prefix bundle_manager/ --prefix novarc-bundle-mig-8/ --delimiter
```

The apt repository buckets. `novarc-repo-unstable-dev` belongs to the profile `ota3-dev` and
`novarc-repo-stable-prod` to `ota3-prod`:

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-repo-unstable-dev --prefix dev/ --prefix test/ --delimiter
```

The stable repository is in step 8.

**Expected:** `PRE` lines for folders, key lines for files, and one status line per prefix.
`novarc-bundle-mig-8/` was not in the prod top-level list the owner pasted, so its prod listing
is expected to print `complete: 0 entries (0 scanned)`; that is a result, not an error.

## Step 6 - Get objects

```bash
./s3-discover.sh get --profile "$PROFILE" --bucket "$BUCKET" --key "bundle-status/novarc-bundle-mig-8_8.0.0-rc2.json"
```

`get` is a read-only get-object. It first reads the size and ETag, then:

1. Refuses an object larger than `--max-bytes` (default `GET_MAX_BYTES`, 1 MB) and prints the
   size. Pass a larger `--max-bytes` to fetch it.
2. Saves it as `.state/s3-discovery/get/<bucket>/<key>` (files mode 600, directories 700) and
   its ETag next to it as `<file>.etag`.
3. If the saved copy already has the same ETag, prints `already saved (same ETag ...)` and does
   not download again.
4. A gzip file is also saved decompressed: the same name without `.gz`, or `<file>.txt`.
5. Prints the size and the first 40 lines on the screen (`GET_SCREEN_LINES`). Binary content is
   not shown; the saved path is printed instead.

`--key` can be repeated. A key that fails prints the exact AWS message and the others still run.
The files are shown only on the screen and written only under `.state/`.

The requested objects, in order. The two bundle-status files of the OTA3 dev artifacts bucket:

```bash
./s3-discover.sh get --profile ota3-dev --bucket novarc-artifacts-ota3-dev --key "bundle-status/novarc-bundle-mig-8_8.0.0-rc2.json" --key "bundle-status/novarc-bundle-infrastructure_1.4.0-rc1.json"
```

The `software_version.json` of the two robots:

```bash
./s3-discover.sh get --profile swr-test --bucket novarc-data-us-west-2-swr-test --key "SWR-9004/NovHealth/software_version.json"
./s3-discover.sh get --profile novai-test --bucket novarc-data-us-west-2-novai-test --key "NovAI-1555/NovHealth/software_version.json"
```

The files of one bundle version, and the apt repository index (step 5 `list`):

```bash
./s3-discover.sh list --profile ota3-dev --bucket novarc-artifacts-ota3-dev --prefix "novarc-bundle-mig-8/8.0.3-rc2/" --depth 2
./s3-discover.sh list --profile ota3-dev --bucket novarc-repo-unstable-dev --prefix "dev/dists/" --delimiter
./s3-discover.sh list --profile ota3-dev --bucket novarc-repo-unstable-dev --prefix "dev/dists/" --name-contains Packages
```

The last command lists every key under `dev/dists/` whose name contains `Packages`, so the index file
is found without knowing the distribution folder. Then fetch it with `get` using the key it
printed (a `Packages.gz` is saved decompressed too).

**Expected:** for `get`, `created: <path>` (first run) or `already saved (same ETag ...)`
(repeat), then `size: N bytes`, then the content. `refused: ...` means the object is over the
limit. For the `list` commands, a status line `complete: ...` or `TRUNCATED: ...` as in step 4.

## Step 7 - Describe and sample the DynamoDB tables

```bash
./s3-discover.sh dynamo
```

To see which tables an account has, without reading an item: `./s3-discover.sh tables --only ota3-releases-unstable,ota3-releases-stable`.

Tables, profile and sample size come from `s3-discovery.conf` (`DYNAMO_TABLES`,
`DYNAMO_PROFILE`, `DYNAMO_MAX_ITEMS`). The region is the profile's region. For each table
it prints:

| Line | Meaning |
| --- | --- |
| `key schema:` | Key attributes with their type, `HASH` or `RANGE` |
| `N items, status ...` | Item count from DynamoDB, refreshed about every 6 hours, so it can lag |
| `history:` | `HASH key only` means one record per key value, so only the latest record per name. A `RANGE` key means several records per name are possible; the sample confirms it |
| `items returned:`, `attributes seen:`, `sample:` | The first `DYNAMO_MAX_ITEMS` items (a limited scan, not a full one) and their attribute names |

The raw describe and scan output is saved as
`.state/s3-discovery/dynamo-<table>.describe.json` and `.scan.json` (mode 600) in DynamoDB
JSON. Paste the printed output for all three tables.

**Expected:** three blocks, one per table, no `failed:` line. If a table prints
`failed: ... AccessDenied`, the role cannot read DynamoDB: report the exact message.

## Step 8 - Bundles in the apt repositories

Order of work: list the stable repository, find its Packages indexes, fetch them, then read the
bundle entries of every saved index. `bundles` makes no AWS call.

### 8.1 List the stable repository

```bash
./s3-discover.sh list --profile ota3-prod --bucket novarc-repo-stable-prod --prefix prod/ --prefix staging/ --delimiter
./s3-discover.sh list --profile ota3-prod --bucket novarc-repo-stable-prod --prefix prod/dists/ --prefix staging/dists/ --name-contains Packages
```

**Expected:** the first command lists the folders under `prod/` and `staging/`. The second lists
every key under each `dists/` folder whose name contains `Packages`, with size and last-modified.
Note the key of the plain `Packages` file in each (the dev repository has
`dev/dists/jammy/main/binary-amd64/Packages`).

### 8.2 Fetch the indexes

Use the keys printed by the previous step. If they match the dev layout, the commands are:

```bash
./s3-discover.sh get --profile ota3-prod --bucket novarc-repo-stable-prod --key "prod/dists/jammy/main/binary-amd64/Packages" --key "staging/dists/jammy/main/binary-amd64/Packages" --max-bytes 20971520
./s3-discover.sh get --profile ota3-dev --bucket novarc-repo-unstable-dev --key "dev/dists/jammy/main/binary-amd64/Packages" --max-bytes 20971520
```

`--max-bytes 20971520` raises the limit to 20 MB, because an index can exceed the 1 MB default.
Each is saved under `.state/s3-discovery/get/<bucket>/<key>`.

**Expected:** `created: <path>` or `already saved (same ETag ...)`, then `size: N bytes` and the
first 40 lines. `refused: ...` means the index is over the limit: raise `--max-bytes`.

### 8.3 List every bundle and its versions

```bash
./s3-discover.sh bundles --file .state/s3-discovery/get/novarc-repo-stable-prod/prod/dists/jammy/main/binary-amd64/Packages
./s3-discover.sh bundles --file .state/s3-discovery/get/novarc-repo-stable-prod/staging/dists/jammy/main/binary-amd64/Packages
./s3-discover.sh bundles --file .state/s3-discovery/get/novarc-repo-unstable-dev/dev/dists/jammy/main/binary-amd64/Packages
```

**Expected:** one line per bundle, sorted by name: `<name> (<count>): <versions>`, versions in
natural order, then `bundle names: N, bundle package entries: M`. For the dev index the totals are
33 and 148. A `not a readable file` error means step 8.2 saved the file under another key: use the
path printed by `get`.

### 8.4 Read one bundle with its components

```bash
./s3-discover.sh bundles --file .state/s3-discovery/get/novarc-repo-stable-prod/prod/dists/jammy/main/binary-amd64/Packages --name novarc-bundle-mig-8
```

**Expected:** for each version of the bundle, a line `<name> <version>: N depends`, then one line
per component as `name (= version)`. `no package named ...` (exit 3) means that index has no such bundle.

## Step 9 - Catalog sources check

One run per profile checks the artifacts bucket against the apt `Packages` index. The profiles, buckets and
repository prefixes are the `CATALOG_CHECK` lines of `s3-discovery.conf`. It only lists and gets objects.

```bash
cd ~/dev/scripts/novhub-local-stack
./s3-discover.sh catalog-check --only ota3-dev
./s3-discover.sh catalog-check --only ota3-prod
```

**Expected:** a report in six blocks, also saved as `.state/s3-discovery/catalog-check/<profile>/report.txt`:
1. Layout, readability and totals: `readable; N objects, B bytes` per bucket and per top-level folder.
2. Index entries: the `Packages` key, ETag, last-modified and the number of `novarc-bundle-*` entries.
3. Coverage: entries with `bundle.toml`, bundle-status and sbom; artifact versions with no index entry.
4. Arrival: per artifact type, how many have a LastModified before or after the `.deb`, plus sample rows.
5. Parse and mapping checks: objects that fail to parse, bundle-status values, name mapping exceptions, version differences.
6. The `-rc-N` version form, where it appears.

The first run reads every object; a second run reuses saved objects whose ETag is unchanged.

| Result | Meaning | What to do |
| --- | --- | --- |
| `NOT READABLE: ...` for a bucket | profile has no read access, is not logged in, or the bucket does not exist | run `aws sso login --sso-session novarc`; if it persists, paste the line |
| `TRUNCATED at --max-keys` | the bucket has more keys than `CATALOG_MAX_KEYS`; counts are lower bounds | raise `CATALOG_MAX_KEYS` in `s3-discovery.conf` and run again |
| `index ...: NOT FOUND in the listing` | the `Packages` key is not under that prefix | check `CATALOG_INDEX_PATH` and the prefixes |
| `skipped: N bytes over the limit` | an object is larger than its `CATALOG_*_MAX_BYTES` | raise the limit and run again |

## Step 10 - Results log

Fill one line per step when you run it.

| Step | Date | Result (ok / differs) | Note |
| --- | --- | --- | --- |
| 1 |  |  |  |
| 2 |  |  |  |
| 3 |  |  |  |
| 4 |  |  |  |
| 5 |  |  |  |
| 6 |  |  |  |
| 7 |  |  |  |
| 8 |  |  |  |
| 9 |  |  |  |
| 11 |  |  |  |

## Step 11 - Robot data inventory

Reads every robot data bucket across the accounts: the robot prefixes, the objects under `<robot>/NovHealth/`, counts per
name pattern, sizes, oldest and newest last-modified, and one saved sample of every distinct format. It only lists and
gets objects. A bucket that a profile cannot read is flagged, not skipped silently.

Which buckets: per profile, every bucket whose name starts with `novarc-data-` (`DATA_BUCKET_PREFIXES`), plus the
`INVENTORY_BUCKET` lines of `s3-discovery.conf` (profile and bucket, probed even when the profile does not list them).
Name patterns and limits are the `INVENTORY_*` keys of the same file; add a pattern line to count a new name.

1. Log in every profile and check the accounts.

   ```bash
   ./aws-profiles-setup.sh
   ```

   ```bash
   ./s3-discover.sh accounts
   ```

   - Expected: every profile row shows `ok`. A row `not logged in` or `wrong account` is fixed before going on: run the first command again and approve the browser login.

2. List the buckets of every account.

   ```bash
   ./s3-discover.sh buckets
   ```

   - Expected: the rows marked `MATCH-data` are the robot data buckets each profile can list. `denied or not logged in` means that profile lists nothing; its buckets are still probed in the next step if they are in the `INVENTORY_BUCKET` lines.

3. Inventory without reading objects (listing only, fast).

   ```bash
   ./s3-discover.sh inventory --no-fetch
   ```

   - Expected: per bucket a block `== inventory profile=P bucket=B` with `robot prefixes: N`, the objects under `NovHealth/`, the pattern table (`software_version`, `installed_packages`, `log`, `other`), the most frequent other names and the names that look like a package report, then the summary table. `UNREADABLE: <exact error>` marks a bucket the profile cannot read; the command then exits 1.

4. Inventory with the format samples.

   ```bash
   ./s3-discover.sh inventory
   ```

   - Expected: the same, plus `distinct formats: N` (JSON key shape, TSV header or first text line per pattern) and `samples saved (...)` with one path per pattern, robot type and format, under `.state/s3-discovery/get/<bucket>/<key>`, files mode 0600. A second run downloads nothing again when the ETags are unchanged.

5. One bucket only (after a fix, or to repeat one block).

   ```bash
   ./s3-discover.sh inventory --profile swr-test --bucket novarc-data-us-west-2-swr-test
   ```

   - Expected: that bucket's block and a summary with one row.

6. Read the results.

   | File | Holds |
   | --- | --- |
   | `.state/s3-discovery/inventory/summary.tsv` | one row per bucket: profile, bucket, status, robots, objects, software_version, installed_packages, package-like |
   | `.state/s3-discovery/inventory/samples.tsv` | pattern, robot type, saved path, key and format of every sample |
   | `.state/s3-discovery/inventory/<bucket>/report.txt` | the printed block of that bucket |
   | `.state/s3-discovery/inventory/<bucket>/objects.tsv` | every object under `NovHealth/`: robot, key, size, last-modified, ETag (the complete listing) |
   | `.state/s3-discovery/inventory/<bucket>/fingerprints.tsv` | key, ETag and format of every object read |

The last line before the saved-file note states whether any `*installed-packages*` object exists:
`installed-packages file: found, N object(s) in total`, or `NOT FOUND in any readable bucket`; the `objects.tsv` of each
bucket is the listing that proves it, and the lines `names that look like a package report` list every name containing
`package`, `installed`, `dpkg`, `apt`, `deb`, `tsv` or `manifest`.

| Result | Meaning | What to do |
| --- | --- | --- |
| `UNREADABLE: ... AccessDenied` for a bucket | the profile has no read access to that bucket, or the bucket belongs to another account | try the profile of the product's own account; send the line to the owner |
| `UNREADABLE: ... NoSuchBucket` | that bucket does not exist in the account of the profile | remove or correct the `INVENTORY_BUCKET` line |
| `cannot list buckets (denied or not logged in)` | the profile cannot call list-buckets | log in again; its buckets are still probed through `INVENTORY_BUCKET` lines |
| `TRUNCATED at --max-robots` or `... have more than N keys` | a bound was reached; counts are lower bounds | raise `INVENTORY_MAX_ROBOTS` or `INVENTORY_MAX_KEYS_PER_ROBOT` and run again |
| `N more not read: --fetch-cap` | more objects than `INVENTORY_FETCH_CAP` match the patterns; formats are from the first N | raise `INVENTORY_FETCH_CAP` |
| `NOT READ <key>: skipped: ... over the limit` | an object is larger than `INVENTORY_FETCH_MAX_BYTES` | raise the limit and run again |

## Not decided here

No catalog design is decided by this document. The scripts only report what exists in S3 and
DynamoDB. Release notes and SBOM are not covered.

## Tests of the scripts

The scripts are tested with a fake `aws` and a temporary home directory, never real AWS and
never the real `~/.aws`:

```bash
bash tests/aws-profiles-setup.test.sh
bash tests/s3-discover.test.sh
bash tests/s3-catalog-check.test.sh
bash tests/s3-inventory.test.sh
```

**Expected:** the last line of each is `passed=N failed=0` (the catalog check prints `N passed, 0 failed`).

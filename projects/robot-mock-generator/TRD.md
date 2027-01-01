# TRD: Mock Robot Generator for the Catalog Database

**Status:** Draft
**Author:** Jason Jaguar Rivero
**Date:** 2026-12-11
**Related PRD:** [PRD.md](PRD.md)

---

## Architecture Overview

```
catalog database (read: bundle_version, bundle_component)
        |
        v
robot-mock.sh generate --(jq)--> catalog-server/.robot-mock/SWR-0001.json, NovAI-0002.json ... + manifest.tsv
                                              |
robot-mock.sh load  --(psql, one transaction per robot)--> robot, robot_snapshot, robot_snapshot_entry
        |                                      (bucket synthetic-mock, marker rule of robot-seed.sh)
        v
catalog read API / catalog-report.sh --robot synthetic-mock[:SWR-0001]   <-- show, verify read the views
robot-mock.sh remove --(DELETE ... WHERE bucket AND report_etag = marker)--> only the mock robots
```

One script, `catalog-server/robot-mock.sh`, in the style of `robot-seed.sh` (same `lib/dev-log-lib`, `protected-lib.sh`, secrets file and temporary 0600 password file, `database.conf`). The script runs only on the owner's machine against the local `catalog` database. It writes nothing outside `.robot-mock/` and the mock rows.

Facts it relies on, from the repository and from CATALOG HUB-111's answers (Clarifications #4 to #8):
- `robot-seed.sh` inserts the robot with its marker in `report_etag`, a snapshot, its entries, sets `latest_snapshot_id` last, and deletes only the row whose bucket, robot id and `report_etag` match.
- The sync stores a report's `name`, `version`, `publisher` and `install_date` as reported, nothing stripped; `robot_snapshot_entry` has the primary key (`snapshot_id`, `name`, `version`), so one report may not list the same pair twice.
- `v_robot_bundle` matches `novarc-bundle-<bundle>` plus the exact version text; `v_robot_component.installed` is true only at the pinned version; a component at another version is listed under other software (`docs/DATABASE.md` section 4).
- The real sync skips a report over 1 MiB and an entry with a name or version over 1024 bytes (`docs/DATABASE.md` section 4); the generator keeps within both so a mock report is one the sync would accept.

## Stack Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Language | Bash, psql, jq | Owner's decision (Clarification #2); jq is the formatter the NovSync producer uses, so indent and key order match the spec |
| Target | database `catalog`, bucket `synthetic-mock`, ids `SWR-<n>` and `NovAI-<n>` in turn (`SWR-0001`, `NovAI-0002`, ...) | Owner's decision (Clarification #1); same isolation as `robot-seed.sh` |
| Marker | the value of `MOCK_MARKER` in `report_etag`; the bucket never starts with `novarc-data-` | Same rule as `robot-seed.sh` (`SEED_BUCKET`, `SEED_MARKER`) |
| Settings | `catalog-server/robot-mock.conf`, `KEY=value`, read by a loop like `robot-seed.sh`; `--robots` and `--packages` override two keys | Repository style; no magic numbers in the script |
| Generated files | `catalog-server/.robot-mock/<ROBOT_ID>.json` and `manifest.tsv`, git-ignored | Owner's decision (Clarification #3) |
| Determinism | no random source; every value is computed from the seed, the robot number and the catalog content | PRD: same settings give the same files |
| Load | one psql run per robot, one transaction, the report passed as a quoted psql variable (`:'rep'::jsonb`) | Values never enter the SQL text unquoted; one failed robot leaves no partial robot |
| Shared code | the small database helpers are copied from `robot-seed.sh`, not moved into a shared file | The repository's scripts each carry their own copy; moving them would change scripts outside this feature |
| Name list | `robot-mock.words`, one word per line, used to build ordinary distro package names | Data in a file, not inline |

## Data Model

No schema change and no migration. The script writes these existing tables, only for the bucket `MOCK_BUCKET` with the marker:

| Table | Written by | Columns set |
|-------|-----------|-------------|
| `robot` | `load` | `bucket`, `robot_id`, `report_etag` (marker), `report_outcome` `ok`, `checked_at` now, then `latest_snapshot_id` |
| `robot_snapshot` | `load` | `robot_pk`, `observed_at` now, `set_hash` = SHA-256 of the report file (lowercase hex), `entry_count` = number of entries |
| `robot_snapshot_entry` | `load` | `snapshot_id`, `name`, `version`, `publisher`, `install_date` (the JSON string) |

`set_hash` holds the file's SHA-256 so a second `load` can tell an unchanged report from a changed one; the sync only compares it for buckets it reads, and nothing reads `synthetic-mock` (Clarification #5). `remove` deletes from `robot` only; snapshots and entries cascade (`ON DELETE CASCADE`, Clarification #4).

### Insert per robot

```sql
BEGIN;
INSERT INTO robot (bucket, robot_id, report_etag, report_outcome, checked_at)
VALUES (:'mb', :'rid', :'marker', 'ok', now()) RETURNING id \gset r_
INSERT INTO robot_snapshot (robot_pk, observed_at, set_hash, entry_count)
VALUES (:r_id, now(), :'sha', 0) RETURNING id \gset s_
INSERT INTO robot_snapshot_entry (snapshot_id, name, version, publisher, install_date)
SELECT :s_id, e->>'name', e->>'version', e->>'publisher', to_jsonb(e->>'install_date')
FROM jsonb_array_elements(:'rep'::jsonb) AS e;
UPDATE robot_snapshot SET entry_count = (SELECT count(*) FROM robot_snapshot_entry WHERE snapshot_id = :s_id) WHERE id = :s_id;
UPDATE robot SET latest_snapshot_id = :s_id WHERE id = :r_id;
COMMIT;
```

### Settings (`robot-mock.conf`)

| Key | Default | Meaning |
|-----|---------|---------|
| `MOCK_BUCKET` | `synthetic-mock` | bucket of every mock robot; refused when it starts with `novarc-data-` |
| `MOCK_MARKER` | `synthetic-mock` | value in `report_etag` |
| `MOCK_ID_PREFIXES`, `MOCK_ID_DIGITS` | `SWR-,NovAI-`, `4` | robot i takes prefix `(i-1) mod count`: `SWR-0001`, `NovAI-0002` |
| `MOCK_ROBOTS` | `200` | N |
| `MOCK_PACKAGES_MIN`, `MOCK_PACKAGES_MAX` | `50`, `2000` | range of the total entries per report |
| `MOCK_COUNT_STEP` | `7919` | spreads the counts between min and max |
| `MOCK_SHARE_ONE`, `MOCK_SHARE_THREE`, `MOCK_SHARE_NOBUNDLE`, `MOCK_SHARE_DISTRO` | `1`, `1`, `1`, `1` | weights of the four Linux kinds |
| `MOCK_WINDOWS_ROBOTS`, `MOCK_WINDOWS_ID_PREFIX` | `4`, `SWR-` | Windows robots, taken from the end of the distro-only block, and their id prefix |
| `MOCK_WINDOWS_FILE` | `robot-mock.windows` | program list of a Windows robot: name, version, publisher, tab-separated; relative to `catalog-server/` |
| `MOCK_SEED` | `1` | seed of the generated content |
| `MOCK_INFRA_BUNDLE`, `MOCK_3RD_BUNDLE` | `infrastructure`, `3rd` | bundles of the three-bundle kind |
| `MOCK_SOFTWARE_BUNDLES` | `novai-7,novai-7-miller,tig-8` | software bundles; robot k uses entry `(k-1) mod count` |
| `MOCK_VERSION_SUFFIX` | `+mock` | appended to a component version to modify it |
| `MOCK_NOVARC_PUBLISHER`, `MOCK_DISTRO_PUBLISHER` | `Novarc Technologies <software@novarctech.com>`, `Ubuntu Developers <ubuntu-devel-discuss@lists.ubuntu.com>` | `publisher` strings of the NovSync spec sample |
| `MOCK_DATE_START`, `MOCK_DATE_DAYS` | `2026-01-01`, `330` | install dates spread over this many days |
| `MOCK_REPORT_MAX_BYTES` | `1048576` | a report larger than this makes `generate` fail |
| `MOCK_OUT_DIR`, `MOCK_WORDS_FILE` | `.robot-mock`, `robot-mock.words` | relative to `catalog-server/` |

### Generation rules

- **Kinds in blocks:** robots `1..N` are split in four consecutive blocks in the order one bundle, three bundles, no bundle, distro only. Each block size is `floor(N * share / total shares)`; the remainder goes one robot each to the kinds in that order, so the sizes add up to N.
- **Pool of released versions:** the catalog is read once with the ordering of `catalog-report.sh` section 3 (integers, `X.Y.Z-rcN` below `X.Y.Z`); only versions with `released` true and at least one component with a pinned version are used.
- **One bundle:** robot k of the block takes the pool entry `(k-1) mod pool size`; report = bundle package `novarc-bundle-<bundle>` at that version + its components (name = `package_name`, version = `pinned_version`).
- **Three bundles:** `MOCK_INFRA_BUNDLE` and `MOCK_3RD_BUNDLE` at their highest released version and one software bundle from `MOCK_SOFTWARE_BUNDLES`, each with its bundle package and components.
- **No bundle:** a pool entry chosen as for one bundle; its components, no bundle package, and the first component by name at `version + MOCK_VERSION_SUFFIX`.
- **Distro only:** nothing else.
- **Windows:** the last `MOCK_WINDOWS_ROBOTS` robots of the distro-only block (the whole block when it is smaller). The report is the program list of `MOCK_WINDOWS_FILE` with generated install dates; no distro packages, so the range of `MOCK_PACKAGES_MIN` and `MOCK_PACKAGES_MAX` does not apply.
- **Distro packages:** every robot except the Windows ones has a target total of entries: `SWR-0001` gets `MOCK_PACKAGES_MAX`; robot i gets `MIN + (i * MOCK_COUNT_STEP) mod (MAX - MIN + 1)`. The generated distro packages fill the target total after the bundle and component entries (at least 0), so no report holds more than `MOCK_PACKAGES_MAX` entries and `SWR-0001` holds exactly that many. Names are `<prefix><word>-<n>` from the words file and a fixed prefix list, never starting with `novarc-`, `n` making each name unique; versions and install dates come from the seed and the entry number.
- **Entries:** deduplicated on (name, version); order by name (as `dpkg-query` does); keys in the order `name`, `version`, `publisher`, `install_date`; written by `jq` (2-space indent, one trailing newline).
- **Manifest** (`manifest.tsv`, one line per robot): robot id, kind, entries, bundle packages, installed component rows, other packages, SHA-256 of the file. Installed component rows = for each bundle package, its components with a pinned version, summed over the bundles. Other packages = entries − bundle packages − distinct (name, version) pairs of those components.

## Command-line contract

```
robot-mock.sh generate [--robots N] [--packages MAX]
robot-mock.sh load | show | verify | remove
robot-mock.sh -h | --help
```

| Command | Does | Output (log lines) | Exit |
|---------|------|--------------------|------|
| `generate` | writes N reports and the manifest into `MOCK_OUT_DIR`; deletes every other `<letters>-<digits>.json` file | `generate: N reports written` (created), `generate: already generated (N reports)`, `generate: removed K stale file(s)` | 0, 1 |
| `load` | removes the mock robots that are not in the manifest, inserts every generated report | `load: removed K robot(s) that are not in the reports`, `load: created R robot(s), already loaded A`; per failing robot an error line | 0, 1 |
| `show` | counts mock robots in the database and the kinds seen | a table: robots, with 1 bundle, with 3 bundles, no bundle with Novarc packages, no bundle without | 0, 1 |
| `verify` | compares `v_robot_bundle`, `v_robot_component`, `v_robot_other_package` of every mock robot with the manifest | `verify: PASS ...` or `verify: FAIL <robot> <what>` | 0, 1 |
| `remove` | deletes the mock robots | `remove: removed R robot(s)`, `remove: already removed` | 0, 1 |

Exit 2: unknown command or option, or an invalid value (`--robots` and `--packages` whole numbers, `--packages` not below `MOCK_PACKAGES_MIN`, `MOCK_BUCKET` letters, digits, `. _ -` only).

Refusals (exit 1, nothing written): `MOCK_BUCKET` starts with `novarc-data-`; a robot in `MOCK_BUCKET` has another marker; a loaded mock robot's snapshot hash differs from its file (`load` names it and says to run `remove` first); a report exceeds `MOCK_REPORT_MAX_BYTES`; a configured bundle has no released version with components (`generate` names it).

## Security

- No secrets are created or printed. The password comes from the secrets file (`SECRETS_FILE` of `database.conf`) through a temporary 0600 password file, never on a command line, in the SQL, on the screen or in a generated file; the temporary file is removed on exit, as in `robot-seed.sh`.
- Values reach SQL only as `psql -v` variables used as `:'name'`; settings and options are validated against a pattern before use; the report content is passed as a quoted literal and parsed as JSON.
- Every `DELETE` and every `INSERT` names `MOCK_BUCKET` and the marker; `remove` reads the marker first and refuses a foreign one. The bucket never starts with `novarc-data-`, so no real robot is read or changed.
- The generated files hold only generated names, versions and the two fixed publisher strings of the NovSync spec sample; `.robot-mock/` is git-ignored.

## Implementation Plan

> Each step is one commit. `bash -n` on every script; `bash tests/robot-mock.test.sh` from step 1.

### Step 1: Settings, script skeleton, test skeleton, ignore rule

- **Files:** `catalog-server/robot-mock.conf`, `catalog-server/robot-mock.words`, `catalog-server/robot-mock.sh`, `catalog-server/tests/robot-mock.test.sh`, `.gitignore`
- **What:** the conf with the keys above; a words file (64 words); `robot-mock.sh` with `--help`, conf loading and validation, option parsing, exit codes, database helpers copied from `robot-seed.sh`, and the refusals that need no database; the test file with its fake `psql` harness (as `catalog-report.test.sh`); the `.robot-mock/` rule in `.gitignore`.
- **Verify:** `bash -n`; `./robot-mock.sh --help` lists every command; the test checks `--help`, unknown command and option, bad numbers, the `novarc-data-` bucket refusal and the missing secrets file.

### Step 2: `generate`

- **Files:** `catalog-server/robot-mock.sh`, `catalog-server/tests/robot-mock.test.sh`
- **What:** the catalog queries (released pool, highest released per named bundle, software bundles), the kind blocks, the entry builders in `jq`, the distro package builder, the size and byte limits, the manifest, the stale file removal, and the `created` and `already generated` output.
- **Verify:** tests with a fake `psql` that answers the catalog queries with fixed rows: spec format of every file (keys in order, strings only, date pattern, 2-space indent, one trailing newline, `jq .` output byte-identical), same bytes on a second run, kind counts for several N and shares, bundle packages per kind, no duplicate pair, largest report equals `--packages`, no report over the byte limit, no `novarc-` package in distro-only reports.

### Step 3: `load` and `remove`

- **Files:** `catalog-server/robot-mock.sh`, `catalog-server/tests/robot-mock.test.sh`
- **What:** the per-robot insert, the existing-robot check (same marker and same hash is `already loaded`; another marker or another hash is refused), `remove` with the marker check, the summary lines.
- **Verify:** tests on the SQL the fake `psql` receives: every statement names the bucket and marker variables, no password in arguments or output, `remove` deletes nothing without the marker, second runs print `already loaded` and `already removed`.

### Step 4: `show` and `verify`

- **Files:** `catalog-server/robot-mock.sh`, `catalog-server/tests/robot-mock.test.sh`
- **What:** the read-only count query, the manifest comparison for the three views.
- **Verify:** tests for the printed table and for PASS and FAIL output with canned query answers.

### Step 5: Documentation

- **Files:** `catalog-server/README.md`, `catalog-server/docs/DATABASE.md`
- **What:** README rows for the script, its conf and words file and the test; a section in `docs/DATABASE.md` with the owner's steps as a table (Step, Who, Status, Command, Expected, If it differs) for generate, load, verify, a read through `catalog-report.sh --robot` and the read API, and remove.
- **Verify:** every command in the section exists; every expected line matches the script's own output strings.

### Step 6: Owner test

- **Files:** none
- **What:** the owner follows the new section of `docs/DATABASE.md` against the live `catalog` database: `generate`, `load`, `verify`, a look through `catalog-report.sh --robot synthetic-mock:SWR-0001` and, with the API running, through `api-client.sh robots`, then `remove`.
- **Verify:** `verify` ends with PASS for every robot; after `remove` the real robot counts of section 8 of `catalog-report.sh` are as before (216 robots; five buckets).

## Test Plan

### Unit Tests

All in `catalog-server/tests/robot-mock.test.sh`, with a fake `psql` on a private `PATH` and the real `jq`; they never touch a database.

| Test | PRD Criterion |
|------|---------------|
| File format: keys and their order, strings only, `install_date` pattern, 2-space indent, one trailing newline, `jq .` output identical | 1 |
| Second `generate` prints `already generated` and no file changes; changed N removes stale files | 2 |
| Kind counts follow the shares and add up to N, for several N and share sets | 3 |
| One-bundle report: bundle package at a released version plus its components at pinned versions | 4 |
| Three-bundle report: infrastructure, 3rd and a software bundle, each at the highest released version | 5 |
| No-bundle report: no `novarc-bundle-*` package, one component at another version | 6 |
| Distro-only report: no `novarc-` package | 7 |
| Largest report equals the maximum, none over it, no duplicate (name, version), none over the byte limit (PRD Constraints) | 8 |
| `load` SQL: bucket and marker in the insert, entries from the report, `set_hash` from the file hash, `latest_snapshot_id` set last | 9 |
| Second `load` prints `already loaded` and runs no insert | 10 |
| `verify` compares the three views with the manifest; PASS and FAIL output | 11 |
| `remove` deletes by bucket and marker only; second run prints `already removed` | 12 |
| A robot with another marker is refused by `load` and `remove` | 13 |
| A `novarc-data-` bucket in the conf is refused by every command | 14 |
| No password in any argument, output, SQL or generated file; `--help` and `-h` | 15 |

### Integration Tests

| Scenario | Tool | PRD Criterion |
|----------|------|---------------|
| `generate`, `load`, `verify` on the live `catalog` database; counts through `catalog-report.sh --robot synthetic-mock:SWR-0001` and `api-client.sh robots` for one robot per kind | the owner, step 6 | 9, 11 |
| `remove`, then section 8 of `catalog-report.sh` shows the earlier robot counts and the `robot-seed.sh` robot is unchanged | the owner, step 6 | 12 |
| `load` a second time and `remove` a second time | the owner, step 6 | 10, 12 |

## Rollout

- [ ] No migration, no deploy.
- [ ] Smoke test: `./robot-mock.sh --help`, then the owner's steps in `docs/DATABASE.md`.
- [ ] Rollback plan: `./robot-mock.sh remove` deletes the mock robots; deleting `catalog-server/.robot-mock/` removes the files; `git revert` of the commits removes the script.

## Clarifications

> Answers to UNBACKED assumptions raised during /implement. Each row backs later steps and
> sessions as `TRD: Clarifications #<n>`. Never record secret values here.

| # | Step | Question | Answer | Source | Date |
|---|------|----------|--------|--------|------|
| 1 | Design | Which database and bucket | database `catalog`, bucket `synthetic-mock`, robot ids `SWR-<n>` and `NovAI-<n>` in turn (`SWR-0001`, `NovAI-0002`, ...), marker rule of `robot-seed.sh` | owner, via COORDINATOR HUB-111 and CATALOG HUB-111 | 2026-12-31 |
| 2 | Design | Language | jq in bash | owner, via COORDINATOR HUB-111 | 2026-12-11 |
| 3 | Design | Where the generated files go | `catalog-server/.robot-mock/`, git-ignored | owner, via COORDINATOR HUB-111 | 2026-12-11 |
| 4 | Design | How the sync stores a report | `name`, `version`, `publisher`, `install_date` as reported, nothing stripped; primary key (`snapshot_id`, `name`, `version`); snapshots and entries cascade from `robot`; `latest_snapshot_id` is set after the snapshot exists | CATALOG HUB-111 | 2026-12-11 |
| 5 | Design | `set_hash` | the sync only compares it for buckets it reads; any text works, so the mock uses the report file's SHA-256 | CATALOG HUB-111 | 2026-12-11 |
| 6 | Design | How a bundle package is recognized | resolved name starts with `novarc-bundle-` (not `novarc-bundle-manager`), joined to `bundle_version` by `novarc-bundle-<bundle>` and exact version | CATALOG HUB-111 | 2026-12-11 |
| 7 | Design | Cohort shares | not fixed by CATALOG's fixtures; a setting, default equal weights | CATALOG HUB-111, me | 2026-12-11 |
| 8 | Design | Which bundles are "software" | not tagged in the catalog; a setting with default `novai-7,novai-7-miller,tig-8`, the released product bundles CATALOG named | me, from CATALOG HUB-111 | 2026-12-11 |
| 9 | Design | Version order of "highest released" | the order of `catalog-report.sh` section 3 (integers, `X.Y.Z-rcN` below `X.Y.Z`), not `sort -V` | me | 2026-12-11 |
| 10 | Design | Which robot gets the maximum report size | `SWR-0001`, so one report always reaches `MOCK_PACKAGES_MAX` | me | 2026-12-11 |
| 11 | Design | Kinds as blocks | consecutive robot ids per kind, so a tester knows a robot's kind from its id and `show` and `verify` stay simple | me | 2026-12-11 |
| 12 | Design | `verify` and stale files | `verify` is not in the PRD's command list: it is how criterion 11 is checked. `generate` deletes every other `<letters>-<digits>.json` file so that the folder holds exactly N report files (criterion 1 after a change of N). There is no `all` command | me | 2026-12-11 |
| 13 | Step 1 | Commands before their step | `generate`, `load`, `show`, `verify` and `remove` exist in step 1 as stubs that print `<command>: not implemented yet` and exit 1, so the checks that run before any database work (options, settings, bucket refusal, secrets file) are tested at once; steps 2 to 4 replace the stubs | me | 2026-12-11 |
| 14 | Step 2 | Script constants and name prefixes | The hash is Park-Miller (multiplier 48271, modulus 2147483647), so values stay below 2^53 in jq; generated versions use major 1-9, minor 0-29, patch 0-19 and the tail `-0ubuntu1`; a day is 86400 seconds; these are named constants at the top of `robot-mock.sh`. The distro name prefixes are the setting `MOCK_NAME_PREFIXES` (default `lib,python3-,fonts-,gir1.2-,node-,golang-,ruby-,perl-`), none may start with `novarc` | me | 2026-12-11 |
| 15 | Step 3 | How `load` sends reports and what it refuses | The report goes to psql on stdin as a dollar-quoted literal (`$mock$`) into a temporary table, never as a command-line value (size limit, visible in `ps`); a report holding `$mock$` is refused. Before any insert `load` refuses a whole run when any robot in `MOCK_BUCKET` has another marker, or a loaded mock robot has another hash; robots with our marker that are not in the manifest are removed before the inserts. `load` needs `manifest.tsv` and the report files (otherwise: run `generate` first). A failing robot prints an error line, the others continue, exit 1 at the end | me | 2026-12-11 |
| 16 | Step 4 | What `verify` compares and how `show` prints | `verify` reads once, read-only, per mock robot (bucket and marker): rows of `v_robot_bundle`, rows of `v_robot_component` with `installed` true, rows of `v_robot_other_package`, and `entry_count`, and compares them with manifest columns 4, 5, 6 and 3. A manifest robot that is not loaded, and a loaded robot with the marker that is not in the manifest, are FAIL lines; any FAIL gives exit 1, otherwise one `verify: PASS <n> robot(s) match the manifest ...` line. `show` prints plain table rows (not log lines): robots, with 1 bundle, with 3 bundles, no bundle with Novarc packages, no bundle without (Novarc = `is_novarc` of `v_robot_other_package`) | me | 2026-12-11 |
| 17 | Step 5 | `jq` check | `generate` checks that `jq` is installed and prints `jq is not installed (sudo apt install jq)` otherwise; `jq` is not added to `prerequisites.conf` (that is a decision for the owner) and is named in the documentation instead | me | 2026-12-11 |
| 18 | Windows robots | How many, which ids, what they hold | a few, added to the set (owner). 4 by default, ids `SWR-` because the real Windows robots are `SWR`; 15 programs with names, versions and publishers as in the real reports; every value is text, while a real report also has empty versions and publishers | owner, me | 2026-12-31 |

## Traceability Matrix

| PRD Acceptance Criterion | TRD Step | Test |
|--------------------------|----------|------|
| 1. `generate` writes N reports in the NovSync format | Step 2 | file format test |
| 2. second `generate` changes nothing | Step 2 | second-run test |
| 3. kinds follow the shares | Step 2 | kind counts test |
| 4. one-bundle report | Step 2 | one-bundle test |
| 5. three-bundle report | Step 2 | three-bundle test |
| 6. no-bundle report with a modified component | Step 2 | no-bundle test |
| 7. distro-only report | Step 2 | distro-only test |
| 8. largest report 2000 entries, no duplicates | Step 2 | size test |
| 9. `load` stores one robot per report | Step 3, 6 | `load` SQL test; owner test |
| 10. second `load` changes nothing | Step 3, 6 | second-run test; owner test |
| 11. report and API show the expected counts | Step 4, 6 | `verify` test; owner test |
| 12. `remove` deletes only mock robots | Step 3, 6 | `remove` test; owner test |
| 13. foreign marker refused | Step 3 | marker test |
| 14. `novarc-data-` bucket refused | Step 1 | bucket refusal test |
| 15. no password in output, `--help` | Step 1 to 4 | secrets and help tests |
| P1 `show` command | Step 4 | `show` test |
| Goal 6 (`created` and `already ...` output) | Steps 2 to 4 | output tests |
| Docs for the owner (project rule: manual procedures are documented) | Step 5 | command and output check |

# Live test of the mock robot generator

This document owns the order of the live test of `./robot-mock.sh`. The commands, the expected output and the failure handling of each step are in [DATABASE.md](DATABASE.md); this document names the step, shows the expected result and points to the failure row.

## 0. What is tested and where

The test proves that the mock robots generated from the real bundle versions of the catalog load into the database, show up in the three robot views, and are removed again without touching any real robot. It also proves that every setup script gives the same result when run again.

- **Host and database:** this machine, the PostgreSQL cluster at `127.0.0.1:5432`, database `catalog`, role `catalog`.
- **Directory:** run every command from `~/dev/scripts/catalog-server`: `cd ~/dev/scripts/catalog-server`.
- **Data changed:** the schema and the catalog rows that parts 1 and 2 create, and the robots of the bucket `synthetic-mock` in part 3. Real robots are never read or changed; `./robot-mock.sh` refuses a bucket that starts with `novarc-data-`.
- **Needs:** `jq --version` prints a version; `./install-prerequisites.sh` has run; an AWS login for part 2 (`./cat-ctl.sh init` logs in when `./cat-ctl.sh ingest --force` reports a login error).

Tick `[ ]` only when the step matches **Expected**. When a step differs, follow the named row and stop there.

## 1. Set up the database (DATABASE.md, section 2)

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./setup-database.sh --check` | lines `[1/7]` to `[7/7]` without `[6/7]`, each `already ...` or `missing`; `done: role catalog and databases catalog, catalog_test are ready` and exit `0` when nothing is missing | `missing` lines: continue with step 2. [DATABASE.md](DATABASE.md), section 2, step 1 |
| 2 | Owner | [ ] | `./setup-database.sh` | `[6/7] login as catalog to catalog over 127.0.0.1:5432: verified`; last line `done: role catalog and databases catalog, catalog_test are ready`; exit `0` | [DATABASE.md](DATABASE.md), section 2, step 2 |
| 3 | Owner | [ ] | `./setup-database.sh` | the same lines with `already ...` on every one except `[6/7] ... verified`; nothing `created`; exit `0` | A `created` line: send the output. [DATABASE.md](DATABASE.md), section 2, step 3 |
| 4 | Owner | [ ] | `./cat-ctl.sh migrate` | `migrations: applied (created)`; again: `migrations: already applied` | [DATABASE.md](DATABASE.md), section 2, step 4 |

## 2. Fill the catalog (DATABASE.md, section 3)

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./cat-ctl.sh ingest --force` | `ingest: finished (exit 0)` | [DATABASE.md](DATABASE.md), section 3, step 1 |
| 2 | Owner | [ ] | `./catalog-report.sh` | report section 1 shows rows in `bundle`, `bundle_version`, `bundle_component` and `robot`; report section 8 lists the robot buckets | [DATABASE.md](DATABASE.md), section 3, step 2 |

## 3. Mock robots (DATABASE.md, section 6)

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./robot-mock.sh generate` | `generate: 200 reports written to .robot-mock (...) (created)`; exit `0` | [DATABASE.md](DATABASE.md), section 6, step 1 |
| 2 | Owner | [ ] | `./robot-mock.sh generate` | `generate: already generated (200 reports in .robot-mock)`; exit `0` | Section 6, step 2 |
| 3 | Owner | [ ] | `./robot-mock.sh load` | `load: created 200 robot(s), already loaded 0`; exit `0` | Section 6, step 3 |
| 4 | Owner | [ ] | `./robot-mock.sh load` | `load: created 0 robot(s), already loaded 200`; exit `0` | Section 6, step 4 |
| 5 | Owner | [ ] | `./robot-mock.sh show` | five rows: `robots 200`, `with 1 bundle 50`, `with 3 bundles 50`, `no bundle, with Novarc packages 50`, `no bundle, without Novarc packages 50` | Section 6, step 5 |
| 6 | Owner | [ ] | `./robot-mock.sh verify` | `verify: PASS 200 robot(s) match the manifest (entries, bundles, installed components, other packages)`; exit `0` | Section 6, step 6; send every `FAIL` line |
| 7 | Owner | [ ] | `./catalog-report.sh --robot synthetic-mock:MOCK-0001` | `entries` 2000; one bundle row with `in_catalog` `t`; components with `installed` `t`; the other packages | Section 6, step 7 |
| 8 | Owner | [ ] | `./catalog-report.sh --robot synthetic-mock:MOCK-0051` | three rows under `== Bundles installed` | Section 6, step 8 |
| 9 | Owner | [ ] | `./catalog-report.sh --robot synthetic-mock --limit 200` | 200 rows; `bundles` is `1` for `MOCK-0001` to `MOCK-0050`, `3` for `MOCK-0051` to `MOCK-0100`, `0` for the rest | Section 6, step 9 |

Step 10 of section 6 (read API) is optional and not part of this test.

## 4. Closing validation and cleanup

| Step | Who | Status | Command | Expected | If it differs |
|------|-----|--------|---------|----------|---------------|
| 1 | Owner | [ ] | `./robot-mock.sh remove` | `remove: removed 200 robot(s)`; exit `0` | Section 6, step 11 |
| 2 | Owner | [ ] | `./robot-mock.sh remove` | `remove: already removed`; exit `0` | Section 6, step 12 |
| 3 | Owner | [ ] | `./catalog-report.sh` | `== 8. Robots per bucket` lists no `synthetic-mock` row | Section 6, step 13 |
| 4 | Owner | [ ] | `bash tests/robot-mock.test.sh` | last line `passed 119, failed 0` | A `FAIL` line: send the output |

The generated files stay in `.robot-mock/` (git-ignored); delete that folder to remove them. The setup and catalog rows from parts 1 and 2 stay; [DATABASE.md](DATABASE.md), section 8 removes them.
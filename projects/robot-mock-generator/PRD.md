# PRD: Mock Robot Generator for the Catalog Database

**Status:** Draft
**Author:** Jason Jaguar Rivero
**Date:** 2026-12-11
**Tickets:** HUB-111
**Track:** Standard
**Related TRD:** Not yet created

---

## Problem Statement

The catalog database holds 216 real robot reads (2026-12-09), and none of them reports a bundle package: the API shows `Bundles (0)` for every robot. The robot side of the catalog (the views `v_robot_bundle`, `v_robot_component`, `v_robot_other_package` and the three API routes built on them) can therefore not be shown, tested or designed against with real data for any robot that has a bundle, several bundles, or a large package list.

The robot report format has changed (NovSync PR 19, spec `/home/jasonrivero/dev/NovSync/docs/software_version_json_spec.md`): every package dpkg knows is reported, with `name`, `version`, `publisher` and `install_date`, up to about 2000 entries per robot. No test fixture, generator or test bucket exists for that format.

`catalog-server/robot-seed.sh` seeds exactly one synthetic robot from one bundle version. It cannot produce a population of robots, a mix of cases or large reports.

Without this tool, NovApi, NovApp and the UI design work on the robot side start from guesses, and the bundle mapping is not exercised at the size and variety of real robots.

## Users & Personas

| Persona | Description | Primary Need |
|---------|-------------|--------------|
| Owner (Jason Jaguar Rivero) | Single developer. Runs the scripts on their own machine next to the local catalog database and read API. | A population of mock robots in the local catalog, with bundle cases and large reports, that can be loaded and removed at will. |
| CATALOG, NovApi and NovApp agents | Claude sessions that work on the catalog, the API and the UI. | Realistic robot data behind the read API, in the new report format, to test the mapping and design screens. |

## Goals

1. `generate` writes N mock robot reports (N set by the owner) in the exact format of the NovSync spec, from real bundle versions and components read from the catalog database. A second run with the same settings changes nothing.
2. The reports hold five kinds of robots: one bundle, three bundles (infrastructure, software, 3rd), no bundle with modified component versions, ordinary distro packages only, and Windows programs only. The share of each kind and the number of Windows robots are settings. Every robot except the Windows ones also holds ordinary distro packages; the largest report reaches the chosen maximum (for example 2000 entries).
3. `load` stores every generated report as a synthetic robot in the `catalog` database under the bucket `synthetic-mock`, robot ids `SWR-<n>` and `NovAI-<n>` in turn (`SWR-0001`, `NovAI-0002`, ...), using the marker rule of `robot-seed.sh`. Loaded mock robots that are not among the reports are removed. A second run changes nothing.
4. `remove` deletes the mock robots and only those, and a second run changes nothing. Real robots and the synthetic robot of `robot-seed.sh` stay untouched.
5. After `load`, the read API and `catalog-report.sh --robot synthetic-mock` show the mock robots with the bundles, components and other packages that each kind is meant to produce.
6. Every command prints `created` when it did the work, `already ...` when it did not, and never prints a secret.

## Non-Goals (Explicitly Out of Scope)

- Uploading reports to S3 or to any test bucket, and running the real `catalog-sync` on the mock reports.
- Changing the catalog schema, the catalog sync, the read API or `robot-seed.sh`.
- Reading or changing any real robot or any bucket whose name starts with `novarc-data-`.
- The fixture files and tests of the catalog repository (`projects/robot-report-fixtures`, owned by CATALOG HUB-111).
- Windows robots and the old report format.
- Realistic Ubuntu package contents: ordinary distro packages carry generated names and versions.

## User Stories

### Must Have (P0)

- As the owner, I want to generate N mock reports in the NovSync format so that the robot side of the catalog has data for every bundle case.
- As the owner, I want to load the generated reports as synthetic robots so that the read API returns them.
- As the owner, I want to remove all mock robots in one command, and nothing else, so that the catalog returns to its real content.
- As the owner, I want each command to be safe to run twice so that a repeated run does no harm.
- As the owner, I want N, the largest report size, the share of each robot kind and the software bundles in one settings file, so that I can vary the load.
- As the owner, I want the same settings and seed to give the same files, so that a second run changes nothing and a failure can be reproduced.

### Should Have (P1)

- As the owner, I want a `show` command that prints how many mock robots of each kind are loaded, so that I can check the result without SQL.

### Nice to Have (P2)

- None.

## Acceptance Criteria

- GIVEN the catalog database holds bundle versions with components, WHEN `generate` runs with N = 20, THEN `.robot-mock/` holds 20 report files, one per robot, and each report file is a JSON array of objects with the keys `name`, `version`, `publisher`, `install_date` in that order, all values strings, `install_date` matching `YYYY-MM-DD`, written with 2-space indentation and exactly one trailing newline, as section 1 of the NovSync spec describes.
- GIVEN the same settings and seed, WHEN `generate` runs a second time, THEN it prints `already generated` and no file changes.
- GIVEN a generated population, THEN each robot belongs to exactly one kind, and the number of robots per kind follows the shares of the settings file, rounded so that the counts add up to N.
- GIVEN a robot of the kind "one bundle", THEN its report holds the package `novarc-bundle-<bundle>` at a released catalog version of that bundle, and that bundle version's components at their pinned versions.
- GIVEN a robot of the kind "three bundles", THEN its report holds one bundle package of `infrastructure`, one of `3rd` and one of a software bundle (set in the settings), each at the highest version of that bundle whose `released` flag is true, with their components. Versions are ordered as in section 3 of `catalog-report.sh`: numbers compared as integers, and `X.Y.Z-rcN` below `X.Y.Z`.
- GIVEN a robot of the kind "no bundle", THEN its report holds no package whose name starts with `novarc-bundle-`, and holds components of one catalog bundle version, of which at least one is at a version other than its pinned version.
- GIVEN a robot of the kind "distro only", THEN its report holds no `novarc-` package.
- GIVEN a robot of the kind "windows", THEN its id is `SWR-<n>`, its report holds the Windows program list of the settings and nothing else, and at least one name starts with `Windows `.
- GIVEN the setting for the largest report size is 2000, THEN no report holds more than 2000 entries, at least one holds that many, and no report holds the same package name and version twice.
- GIVEN generated reports, WHEN `load` runs, THEN the `catalog` database holds one robot per report with bucket `synthetic-mock` and the marker of `robot-seed.sh`'s rule, and one snapshot that holds exactly the entries of the report, with name, version, publisher and install date stored as reported (name unchanged, including `:amd64`).
- GIVEN loaded mock robots, WHEN `load` runs a second time, THEN it prints `already loaded` and the row counts do not change.
- GIVEN loaded mock robots, WHEN `catalog-report.sh --robot synthetic-mock:SWR-0001` and the read API are asked for a mock robot of each kind, THEN the bundles listed equal the bundle packages of its report that match a catalog bundle version, the components listed are all components of those bundles with `installed` true only at the pinned version, and the other packages are every remaining entry, including the `novarc-*` components of a no-bundle robot and every component installed at another version.
- GIVEN loaded mock robots, WHEN `remove` runs, THEN every robot with bucket `synthetic-mock` and the marker is gone together with its snapshots and entries, the robot counts of every other bucket and the robot of `robot-seed.sh` are unchanged, and a second run prints `already removed`.
- GIVEN a robot in the bucket `synthetic-mock` whose marker differs from the mock marker, WHEN `load` or `remove` runs, THEN it is refused or left untouched, and the output says so.
- GIVEN the settings name a bucket that starts with `novarc-data-`, WHEN any command runs, THEN it refuses to run.
- GIVEN any command, THEN no database password appears on a command line, on the screen or in a generated file, and the script supports `-h` and `--help`.

## Constraints

- **Deadline:** none
- **Tech stack:** Bash, psql and jq, as decided by the owner (the report bytes come from jq, the producer's own formatter); settings in a `.conf` file; no new language.
- **Dependencies:** the catalog database with bundle versions and components (`./build.sh run`), the migration that creates the robot tables (0004), the report format of NovSync PR 19, the marker rule and secrets handling of `robot-seed.sh`, the settings style of `database.conf`.
- **Other:** target database `catalog` from `database.conf`, bucket `synthetic-mock`, robot ids `SWR-<n>` and `NovAI-<n>` in turn (`SWR-0001`, `NovAI-0002`, ...); in every report but the Windows ones no name holds a space or a capital letter; generated files in the git-ignored folder `catalog-server/.robot-mock/`; a generated report stays under 1 MiB, the size above which the real sync skips a report (`docs/DATABASE.md` section 4); the password comes from the secrets file through a temporary 0600 file; the software bundles for the three-bundle kind default to `novai-7`, `novai-7-miller` and `tig-8` (released product bundles named by the catalog agent, set in the settings file); the sync stores a report's `name` unchanged and `set_hash` is not compared for a bucket no sync reads, so the load needs no hash rule beyond a unique text.

## Open Questions

> Must be empty (all answered) before TRD generation begins.

- [x] Which database? Answered by the owner: `catalog`, bucket `synthetic-mock`, as `robot-seed.sh` does.
- [x] Which language? Answered by the owner: jq in bash.
- [x] Where do generated files go? Answered by the owner: `catalog-server/.robot-mock/`, git-ignored.
- [x] How does the sync store a report? Answered by CATALOG HUB-111: `name`, `version`, `publisher` and `install_date` as reported, nothing stripped; `set_hash` is only compared by the sync.
- [x] Which bundle is "software"? Decided here as a setting: `novai-7`, `novai-7-miller`, `tig-8`, each robot using one; the owner changes the setting if another choice is wanted.

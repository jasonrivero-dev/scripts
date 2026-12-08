# catalog-sync: end-to-end run on the laptop

## What this tests

`e2e.sh` installs the prerequisites, sets up the databases, builds, runs the unit and integration tests, builds and installs the package, logs `novarc` in to AWS, adds the `aws_profile` lines to the installed sync config and runs the first real sync. It never calls `purge-catalog.sh`.

## Steps

1. Go to the scripts directory.

   ```bash
   cd ~/dev/scripts/catalog-server
   ```

2. List the phases (read-only).

   ```bash
   ./e2e.sh --list
   ```

3. Run everything.

   ```bash
   ./e2e.sh
   ```

   - Enter the sudo password when asked.
   - At phase 11 the script pauses with `Press Enter to start the login`. Press Enter, open the printed URL and confirm the code in the browser. A second confirmation may be asked.
   - Phase 2 with a role `catalog` from an earlier run: it reuses the password of the earlier secrets file when that still logs in, otherwise it resets the role password and says `reset automatically`. Nothing to do by hand; the password is never printed.
   - Expected: every phase `ok` in the result table, exit code 0.

4. If a phase fails, the script prints `FAILED at phase X (n/15)` and `continue with: e2e.sh --from X`. Fix the cause, then run:

   ```bash
   ./e2e.sh --from X
   ```

   Options: `--list`, `--from PHASE`, `--only P,Q`, `--yes`. There is no `status` option; use `./build.sh status`.

5. Afterwards:

   ```bash
   ./build.sh status
   ```

   ```bash
   ./catalog-report.sh
   ```

   Dev interval: `./build.sh start --interval 30s`. Default interval: `./build.sh start --interval default`.

## Phases

| # | Phase | Needs |
|---|-------|-------|
| 1 | prerequisites | sudo |
| 2 | database | sudo |
| 3 | access | sudo |
| 4 | migrate | |
| 5 | build | |
| 6 | test-unit (format check, lint and unit) | |
| 7 | test-integration (PostgreSQL `catalog_test`) | |
| 8 | audit (`cargo audit`; accepted advisories from `audit-accepted.txt` in the catalog-server repository) | |
| 9 | package (`cargo deb`) | |
| 10 | install | sudo |
| 11 | aws (device-code login as `novarc`) | browser |
| 12 | config (adds the `aws_profile` lines to `/etc/novarc/catalog/catalog-sync.toml`, backup first) | sudo |
| 13 | run (first real sync) | sudo |
| 14 | status | |
| 15 | report | |

## Known cases

| Output | Cause | Action |
|--------|-------|--------|
| First timer run FAILED in `build.sh status` | The package starts the service at install, before the aws phase has logged `novarc` in. | Expected. Phase 13 is the real first run. |
| `member, new login needed` in the access phase | Group membership applies after a new login. | Files in `/etc/novarc/catalog` are read through sudo until then. |
| `not installed: ...` in phase 13 | The package did not install the user `novarc`, the binary or the config. | The message names what is missing. |

## Requirements outside the scripts

`~/.aws/config` holds `[sso-session novarc]` and the profiles `ota3-dev` and `ota3-prod` (`aws-profiles-setup.sh`).

## Limit

The aws CLI writes the SSO token cache as 0600 in a 0700 directory. Only `sudo -u novarc` reads it; the scripts do this.

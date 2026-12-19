# Cloud Synthetic Data Ingest Runbook (`cloud-ingest.sh`)

Safely probes, ingests, audits, and removes synthetic weld runs in **OpenSearch** and **Postgres** over SSH tunnels across **`dev`** and **`test`** environments using the same workflow and commands.

> **Interactive execution required:** All live write and delete commands must be run manually by an operator in an interactive terminal, verifying each expected count before moving to the next step.

---

## Safety Guarantees

- **Probe first:** Always ingest **1 run** (`--probe`), verify both stores, and delete it before running a multi-run batch.
- **Audited before and after every write/delete:** `cloud-ingest.sh` inspects OpenSearch mappings and existing synthetic run IDs in both OpenSearch and Postgres before writing and again afterward. Partial or conflicting synthetic state halts immediately with no bypass flag.
- **Strictly scoped deletes (never robot-wide):** `--remove` matches only this tool's synthetic job ID in OpenSearch and its reserved synthetic run-ID floor in Postgres—never `robot_id` alone, so real runs on a target robot are untouched.
- **No incremental top-up (`--runs <N>` is always absolute):** `--runs N` means *"the entire synthetic batch from base must equal `N` runs,"* never *"add `N` more."* Remove first (or trim with `--remove --count <M>`), then ingest from a clean state.
- **Port `443` SigV4 pinning:** OpenSearch tunnels bind `:443` on the loopback IP so AWS SigV4 `Host` signatures match server-side.
- **Scrubbed logs (`0600`):** Credentials/hosts are passed via subprocess environment (never CLI args), and scrubbed logs (`ARN`s, tokens, auth headers redacted) are written to `.state/cloud-ingest-logs/` (`0600`). Check that log file if an error occurs.
- **Missing `weld_monitoring_presets` row stops safely:** `perfload` cycles a run's `weld_summary` codes through every combo in `INGEST_PRESET_COMBOS` (`perf-ingest`, `perf-ingest-2`, `perf-ingest-3`). If a preset row is missing, the tool stops before writing and names the missing combo(s).

---

## Quick Start: Ingest N Runs, Start to Finish

The bottom line. Run steps 1-5 in order, from `~/dev/scripts/novhub-local-stack`, and the batch is
ingested and verified. Run step 6 whenever you want that batch gone again (same env vars - just
re-run `./ingest-env.sh up` first if you're in a new terminal session). Everything after this
section is detail - what each step checks, how to trim instead of removing everything, and what to
do if a step fails.

```bash
# 1. Set your targets once per terminal session.
export INGEST_ENV="dev"              # "dev" or "test"
export INGEST_ROBOT_ID="1555"
export INGEST_TEMPLATE="$HOME/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json"
export INGEST_RUNS="100"             # however many runs you want this batch to total
export INGEST_SPREAD_DAYS="7"        # how many days back to scatter run start times; 7 is
                                      # perfload's own default (0 means within the last 24h)

# 2. Bring up AWS/tunnels/hosts/connectivity for the environment (safe to re-run; skips what's
#    already up).
cd ~/dev/scripts/novhub-local-stack
./ingest-env.sh up --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"

# 3. One-time per robot: seed the weld-procedure presets perfload needs (safe to re-run - it only
#    inserts whichever of the three are still missing; already-seeded ones are left alone).
./cloud-preset-seed.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --apply

# 4. Ingest. (${INGEST_SPREAD_DAYS:-7} falls back to 7 if that variable isn't set in this shell -
#    e.g. a fresh terminal where only INGEST_ENV/INGEST_ROBOT_ID got re-exported for a new target.)
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --runs "$INGEST_RUNS" \
  --template "$INGEST_TEMPLATE" --spread-days "${INGEST_SPREAD_DAYS:-7}"

# 5. Verify the robot's real total grew by exactly $INGEST_RUNS.
./perf-rank-robots.sh --target "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"
```

Step 4 ends with `[RESULT] Verification passed.` on success - if it doesn't, stop and see Section 3
below before retrying.

```bash
# 6. Remove this batch (type $INGEST_ROBOT_ID when prompted), then verify the total returns to
#    what it was before step 4.
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --confirm-delete
./perf-rank-robots.sh --target "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"
```

To trim only some of the batch instead of all of it, see Section 3's "Remove Examples" table.

---

## 1. Environment Configuration

### Environment Variables

Set these once in your shell session instead of repeating flags on every command:

```bash
export INGEST_ENV="dev"       # "dev" or "test"
export INGEST_ROBOT_ID="1555" # Optional - falls back to DEV_/TEST_INGEST_ROBOT_ID in cloud-env.env if unset
export INGEST_TEMPLATE="$HOME/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json"
```

The repository already includes [`ingest-env.sh`](../ingest-env.sh) for setup and teardown. Run it from the repository directory so its relative script and state paths resolve correctly.

---

## 2. Bring Up Environment & Record Baseline (`R`)

Run all commands from one terminal in `~/dev/scripts/novhub-local-stack`:

```bash
cd ~/dev/scripts/novhub-local-stack
./ingest-env.sh up
```

*(Note: `cloud-check.sh`, `perf-rank-robots.sh`, and `cloud-ingest.sh` automatically create `.venv` and run `pip install -q -r requirements.txt` if missing.)*

### Environment-Specific Connectivity & Preset Checks

| Check | `dev` Expected | `test` Expected | If It Differs |
|-------|----------------|-----------------|----------------|
| **AWS Account** | `905418409424` (`novai-dev`) | `978364618948` (`novai-test`) | Any other account: stop immediately. |
| **Bastion SSH** | Handled by tunnel config | `~/.ssh/bastion-ssh.pem` (`-rw-------`) authorized on bastion (per `TEST-BASTION-ACCESS-HOWTO.md` §3, steps 1–4; step 5 optional) | Stop and report failure output. |
| **`cloud-check.sh`** | `opensearch_sigv4.ok: true`, zero 15s timeouts | `db.ok: true`, `opensearch_basic_auth.ok: true`, no 15s timeout. `opensearch_sigv4.ok` is `false` with only `health=403` (`opensearch-API-role` lacks `cluster:monitor/health`), while `_count` passes | Any other error or `_count` failure: stop and inspect/report output. |
| **Preset Seeding** | Run preview/apply commands below | Run preview/apply commands below | If `error: ... user_id is not nullable`: nothing written; report error. |

Before seeding presets, preview the required rows:

```bash
./cloud-preset-seed.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"
./cloud-preset-seed.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --apply
```

The second command is only needed when the preview reports `would insert ...`; `already present` means no change is required.

Record the robot's baseline run count as **`R`** and run a dry-run audit:

```bash
./perf-rank-robots.sh --target "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --probe --dry-run
```

- **Rank command:** Prints the current run total; record this as **`R`**. On large robots in `test`, the rank display may be capped at `10000+`; record that exact result rather than treating it as a numeric count.
- **Dry-run:** Ends with `(--dry-run: nothing written, perfload not invoked)`. If leftover/partial synthetic data is reported, reconcile or remove before proceeding.

---

## 3. Probe, Batch Ingest & Cleanup Workflow

Use the same commands for the **1-run probe**, **optional 50-run stepping stone**, or **full target batch (`<N>`)**. Omitting both `--runs` and `--probe` uses the default target of 5,000 runs, adjusted to the remaining count needed by the current run total:

### Ingest & Verify (`<K>` = `1` for probe, `50` for stepping stone, or `<N>` for target batch)

```bash
# For 1-run probe:
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --probe \
  --template "$INGEST_TEMPLATE"

# For a batch of <K> runs (e.g., 50 or 20000; ~1 hour for 20,000 runs):
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --runs "<K>" \
  --template "$INGEST_TEMPLATE"
```

Optional: add `--spread-days <DAYS>` to either command above to control how far back perfload
randomly scatters each run's start time (not sequential - runs may overlap each other in time).
Ingest-only (rejected together with `--remove`). Defaults to 7 if omitted; `0` means every run
lands within the last 24h.

#### Ingest Examples

| Scenario | Command |
|----------|---------|
| 1-run probe, default 7-day spread | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --probe --template "$INGEST_TEMPLATE"` |
| 1-run probe, all runs within the last 24h | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --probe --template "$INGEST_TEMPLATE" --spread-days 0` |
| 50-run stepping stone, default spread | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --runs 50 --template "$INGEST_TEMPLATE"` |
| 500-run batch, spread over 30 days | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --runs 500 --template "$INGEST_TEMPLATE" --spread-days 30` |
| 20,000-run target batch (~1 hour), default spread | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --runs 20000 --template "$INGEST_TEMPLATE"` |
| Default target (~5,000 runs), no flags | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --template "$INGEST_TEMPLATE"` |
| Dry-run preview only (writes nothing) | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --probe --dry-run` |

Verify all of the following before proceeding:
1. **Status:** Ends with `[RESULT] Verification passed.`.
2. **OpenSearch delta:** **`<K>` x 51** documents (`51` for probe; `2,550` for 50 runs; `1,020,000` for 20,000 runs).
3. **Postgres rows:** **`<K>`** association rows (`1` for probe; `50` for 50 runs; `20,000` for 20,000 runs).
4. **Rank check:** `./perf-rank-robots.sh --target "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"` equals **`R + <K>`** when the value is numeric. If `R` or the result is `10000+` in `test`, verify it is capped consistently and do not subtract or add a numeric delta.

After the 1-run probe, remove it and verify the rank returns to **`R`** before starting a 50-run, target, or default batch:

```bash
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --confirm-delete
./perf-rank-robots.sh --target "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"
```

> **Reference benchmark (20,000 runs):** Matches the dev ingest in `.state/cloud-ingest-logs/cloud-ingest-dev-20261125T000547Z.log` (`processed 20000 runs (1 robots x 20000 runs, 50 points/run)`). If an error occurs on a large batch, check both command output and `.state/cloud-ingest-logs/`.

### Remove Batch or Trim Runs

```bash
# Full synthetic batch removal (type $INGEST_ROBOT_ID when prompted):
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --confirm-delete
./perf-rank-robots.sh --target "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID"   # Must return to R

# Or trim <M> newest runs without rebuilding the rest of the batch:
./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --count "<M>" --confirm-delete
```

#### Remove Examples

| Scenario | Command |
|----------|---------|
| Preview removal only (no delete) | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove` |
| Remove the entire synthetic batch | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --confirm-delete` |
| Preview trimming the 500 most recent runs (no delete) | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --count 500` |
| Trim the 500 most recently added runs | `./cloud-ingest.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --count 500 --confirm-delete` |

- **Full remove:** Deletes all synthetic OpenSearch documents (`runs * 51`) and Postgres association rows (`runs`) for that batch and returns rank to **`R`**.
- **Partial trim (`--count <M>`):** Expected output is `[RESULT] Removal verified: the <M> requested run(s) are gone; the rest of the batch is intact.`.

---

## 4. Resizing & Teardown

- **Never re-run `--runs` over an existing batch:** Running `--runs 20000` or `--runs 8000` on top of an existing `10000`-run batch fails the pre-ingest audit without writing. Always `--remove` back to `R` first (or use `--remove --count <M>` to trim), then ingest `<NEW_TOTAL>`.
- **Target another robot:** Update `INGEST_ROBOT_ID="<NEW_ID>"` (or pass `--robot-id <NEW_ID>`); `cloud-ingest.sh` verifies the robot exists in NovApi before touching OpenSearch or Postgres.
- **Undo seeded presets (optional, after synthetic runs are removed):**
  ```bash
  ./cloud-preset-seed.sh --env "$INGEST_ENV" --robot-id "$INGEST_ROBOT_ID" --remove --apply
  ```
  *(Omit `--apply` to preview only.)*
- **Close tunnels & clean `/etc/hosts`:**
  ```bash
  ./ingest-env.sh down
  ```
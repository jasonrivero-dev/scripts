# Dev Cloud Synthetic Data Ingest Runbook (`cloud-ingest.sh`)

Safely probes, ingests, audits, and removes synthetic weld runs in **`novai-dev`** OpenSearch and Postgres over SSH tunnels.

All live cloud write and delete commands must be run manually by an operator in an interactive terminal, verifying each expected count before moving to the next step.

---

## Safety Guarantees

* **Probe first:** Always ingest **1 run** (`--probe`), verify both stores, and delete it before running a multi-run batch.
* **Audited before and after every write/delete:** `cloud-ingest.sh` inspects OpenSearch mappings and existing synthetic run IDs in both OpenSearch and Postgres before writing and again afterward. Partial or conflicting synthetic state halts immediately with no bypass flag.
* **Strictly scoped deletes (never robot-wide):** `--remove` matches only this tool's synthetic job ID in OpenSearch and its reserved synthetic run-ID floor in Postgres—never `robot_id` alone, so real runs on a dev robot (e.g., `1555`) are untouched.
* **No incremental top-up (`--runs <N>` is always absolute):** `--runs N` means *"the entire synthetic batch from base must equal `N` runs,"* never *"add `N` more."* To increase or decrease batch size, remove first (or trim with `--remove --count <M>`), then ingest from a clean state.
* **Port `443` SigV4 pinning:** OpenSearch tunnels bind `:443` on the dev loopback IP so AWS SigV4 `Host` signatures match server-side.
* **Scrubbed logs (`0600`):** Credentials/hosts are passed via subprocess environment (never CLI args), and scrubbed logs (`ARN`s, tokens, auth headers redacted) are written to `.state/cloud-ingest-logs/` (`0600`). Check that log file if an error occurs.
* **Missing `weld_monitoring_presets` row stops safely:** If the target robot has no preset row in Postgres, the tool stops before writing and names `./cloud-preset-seed.sh --env <env> --robot-id <id>`, which adds the row (report first, `--apply` to insert).

---

## 1. Verify Dev Access & Baseline Count (`R`)

Run all commands from one terminal in `~/dev/scripts/novhub-local-stack` (replace `1555` with `--robot-id <ID>` throughout if targeting a different dev robot):

```bash
cd ~/dev/scripts/novhub-local-stack
```

*(Note: `cloud-check.sh`, `perf-rank-robots.sh`, and `cloud-ingest.sh` automatically create `.venv` and run `pip install -q -r requirements.txt` if missing.)*

### 1.1 Authenticate AWS SSO & verify admin role
```bash
aws sso login --profile novai-dev
aws sts get-caller-identity --profile novai-dev --query Arn --output text
```
**Expected:** Prints an ARN starting with `arn:aws:sts::905418409424:assumed-role/AWSReservedSSO_AdministratorAccess_`. Stop if different.

### 1.2 Ensure `/etc/hosts` mapping & open tunnels
```bash
./cloud-hosts.sh add --env dev
./cloud-tunnel.sh status --env dev
```
If either `DB` or `OpenSearch` is `closed`:
```bash
./cloud-tunnel.sh open --env dev
./cloud-tunnel.sh status --env dev
```
**Expected:** Both forwards report `open`.

### 1.3 Verify connectivity & SigV4 auth
```bash
./cloud-check.sh --env dev
```
**Expected:** `opensearch_sigv4.ok: true` and zero 15-second timeouts.

### 1.4 Record the robot's real starting run count (`R`)
Requires `perf-targets.dev.env` and `0600` secret `.state/secrets/perf-test-user-dev.secret`:
```bash
chmod 600 .state/secrets/perf-test-user-dev.secret
./perf-rank-robots.sh --target dev --robot-id 1555
```
**Expected:** Prints the robot's current total run count. Record this number as **`R`**. All checks below are measured relative to **`R`**.

### 1.5 Dry-run synthetic state audit (writes nothing)
```bash
./cloud-ingest.sh --env dev --probe --dry-run
```
**Expected:** Audits existing synthetic state cleanly, prints a 1-run plan, and ends with:
```text
(--dry-run: nothing written, perfload not invoked)
```
If it reports leftover/partial synthetic data or an existing batch you didn't expect, reconcile/remove before proceeding.

---

## 2. Run & Clean Up the 1-Run Probe

### 2.1 Ingest 1 probe run
```bash
./cloud-ingest.sh --env dev --probe \
  --template ~/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json
```
**Expected (starting from `R`):**
* `[RESULT] Verification passed.`
* OpenSearch delta & synthetic audit: **1 run / 51 documents**.
* Postgres synthetic audit: **1 run / 1 association row**.
* Rank total: **`R + 1`**.

### 2.2 Remove the probe & confirm return to `R`
```bash
./cloud-ingest.sh --env dev --remove --confirm-delete
```
Type `1555` (the target robot ID) when prompted. **Expected:** **51 OpenSearch documents** and **1 Postgres association row** deleted, post-delete audit confirms both stores clear.

Verify rank is back to **`R`**:
```bash
./perf-rank-robots.sh --target dev --robot-id 1555
```

---

## 3. Optional 50-Run Stepping Stone (Recommended Before Thousands)

Before a multi-thousand run load, validate batch behavior with 50 runs, then clean it up:

```bash
./cloud-ingest.sh --env dev --runs 50 \
  --template ~/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json
```
**Expected:** **50 runs**, **2,550 OpenSearch documents** ($50 \times 51$), **50 Postgres association rows**, rank **`R + 50`**, and `[RESULT] Verification passed.`

Remove before ingesting your final target size (run IDs always restart from the same base):
```bash
./cloud-ingest.sh --env dev --remove --confirm-delete
./perf-rank-robots.sh --target dev --robot-id 1555   # Must return to R
```

---

## 4. Ingest Your Target Batch (`<N>` Runs)

Pass the exact synthetic batch size `<N>` (or omit `--runs` and `--probe` to fill up to `DEFAULT_TARGET_TOTAL` defined in `cloud-ingest.py`):

```bash
./cloud-ingest.sh --env dev --runs <N> \
  --template ~/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json
```

**Verify all four before running tests or captures:**
1. OpenSearch document delta: **`<N>` $\times$ 51**.
2. Postgres association rows: **`<N>`**.
3. Rank total (`./perf-rank-robots.sh --target dev --robot-id 1555`): **`R + <N>`**.
4. Output ends with **`[RESULT] Verification passed.`**

---

## 5. Resizing, Trimming, Targeting Another Robot & Teardown

### Changing Batch Size (Never Re-run `--runs` Over an Existing Batch)
Running `--runs 20000` (or `--runs 8000`) on top of an existing `10000`-run batch **will fail the pre-ingest audit** without writing anything.
* **To replace with a larger or smaller batch from scratch:**
  ```bash
  ./cloud-ingest.sh --env dev --remove --confirm-delete
  ./perf-rank-robots.sh --target dev --robot-id 1555   # Confirm back to R
  ./cloud-ingest.sh --env dev --runs <NEW_TOTAL> \
    --template ~/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json
  ```
* **To trim `<M>` newest runs off an existing batch without rebuilding:**
  ```bash
  ./cloud-ingest.sh --env dev --remove --count <M> --confirm-delete
  ```
  **Expected:** `[RESULT] Removal verified: the <M> requested run(s) are gone; the rest of the batch is intact.`

### Targeting a Different Robot
Append `--robot-id <ID>` to any `cloud-ingest.sh` or `perf-rank-robots.sh` command above. The script verifies `<ID>` exists in NovApi's robot list before touching OpenSearch or Postgres.

### Closing Tunnels When Finished
```bash
./cloud-hosts.sh remove --env dev && ./cloud-tunnel.sh close --env dev
ps aux | grep '[c]loud-tunnel-dev'
```
---

## 6. The Test Environment (`--env test`)

`cloud-ingest.sh --env test` runs the same tool against the test account (AWS profile `TEST_AWS_PROFILE` of `cloud-env.env`, set to `novai-test`, secrets in `.state/secrets/novai-test/`). Every rule of sections 0 to 5 applies. `TEST_INGEST_ROBOT_ID` is empty in `cloud-env.env`, so every command names the robot with `--robot-id`. Write and delete commands run in an interactive terminal, one at a time.

| Step | Command | Expected | If it differs |
|------|---------|----------|---------------|
| 1 | `cd ~/dev/scripts/novhub-local-stack` | prompt in that directory | |
| 2 | `aws sso login --profile novai-test` | `Successfully logged into Start URL` | stop; log in as the profile asks |
| 3 | `aws sts get-caller-identity --profile novai-test --query Arn --output text` | an ARN starting `arn:aws:sts::978364618948:assumed-role/AWSReservedSSO_AdministratorAccess_` | any other account: stop |
| 4 | Follow [TEST-BASTION-ACCESS-HOWTO.md](TEST-BASTION-ACCESS-HOWTO.md) section 3, steps 1 to 4 (step 5 of that guide is optional) | `~/.ssh/bastion-ssh.pem` exists with mode `-rw-------` and the key is authorized on the bastion | a failure: stop and send the output |
| 5 | `./cloud-hosts.sh add --env test` | the `/etc/hosts` line is present | |
| 6 | `./cloud-tunnel.sh open --env test` then `./cloud-tunnel.sh status --env test` | both forwards `open` | |
| 7 | `./cloud-check.sh --env test` | `db.ok: true`, `opensearch_basic_auth.ok: true`, no 15-second timeout. On test, `opensearch_sigv4.ok` is `false` with only `health=403` in its error: the SigV4 identity is mapped to `opensearch-API-role`, which lacks `cluster:monitor/health`; the `_count` call passes | any other error, or a `count=` failure: send the output |
| 8 | `./perf-rank-robots.sh --target test --robot-id 1555` | the robot's current run total; record it as `R` | |
| 8a | `./restore-perfload.sh` | `created: ~/dev/opensearch-ingester/cmd/perfload/main.go` or `already exists`; the ingester checkout has no committed `cmd/perfload`, so a `git stash -u` removes it | `no stash ... holds` : the file is gone from every stash, stop and report |
| 8b | `./cloud-preset-seed.sh --env test --robot-id 1555`, then `./cloud-preset-seed.sh --env test --robot-id 1555 --apply` | the first prints `would insert 1 preset ...`, the second `created: preset id N for robot 1555`; `already present` when it exists | `error: ... user_id is not nullable`: nothing was written, report it |
| 9 | `./cloud-ingest.sh --env test --robot-id 1555 --probe --dry-run` | ends with `(--dry-run: nothing written, perfload not invoked)` | leftover synthetic state: reconcile before going on |
| 10 | `./cloud-ingest.sh --env test --robot-id 1555 --probe --template ~/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json` | `[RESULT] Verification passed.`; 1 run, 51 documents, 1 association row; rank `R + 1` | send the output |
| 11 | `./cloud-ingest.sh --env test --robot-id 1555 --remove --confirm-delete` (type `1555` when asked) | 51 documents and 1 association row deleted; both stores clear | |
| 12 | `./perf-rank-robots.sh --target test --robot-id 1555` | back to `R` | |
| 13 | `./cloud-ingest.sh --env test --robot-id 1555 --runs 20000 --template ~/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json` (about one hour) | 20,000 runs, 1,020,000 documents, 20,000 association rows; `[RESULT] Verification passed.` | send the output and the log in `.state/cloud-ingest-logs/` |
| 14 | `./perf-rank-robots.sh --target test --robot-id 1555` | `R + 20000` (the rank display stops counting at `10000+` on a large robot) | |
| 15 | `./cloud-hosts.sh remove --env test` then `./cloud-tunnel.sh close --env test` | tunnels closed | |

To undo step 8b after the synthetic runs are removed: `./cloud-preset-seed.sh --env test --robot-id 1555 --remove --apply` (without `--apply` it only reports).

The batch size of 20,000 runs matches the dev ingest recorded in `.state/cloud-ingest-logs/cloud-ingest-dev-20261125T000547Z.log`: `processed 20000 runs (1 robots x 20000 runs, 50 points/run)`.

To remove the batch again: `./cloud-ingest.sh --env test --robot-id 1555 --remove --confirm-delete`.

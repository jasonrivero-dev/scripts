# Network, Trace & Performance Capture Runbook

General guide for capturing browser HARs, Chrome DevTools Performance traces, automated Playwright metrics (`perf-capture.sh`), server/DB slow logs, and standalone or BEFORE/AFTER HTML reports (`perf-report.sh`).

Supports all three test targets:
* **`local`** — Full local stack (`http://localhost:5173` $\rightarrow$ `http://localhost:3000` with local OpenSearch/Postgres). See [LOCAL-STACK-RUNBOOK.md](./LOCAL-STACK-RUNBOOK.md).
* **`dev-local`** — Cloud-Local mode (`http://localhost:5173` $\rightarrow$ `http://localhost:3000` connected to `novai-dev` cloud DB/OpenSearch via `./cloud-local.sh start --env dev`). See [CLOUD-LOCAL-RUNBOOK.md](./CLOUD-LOCAL-RUNBOOK.md).
* **`dev`** — Deployed dev site (`https://dev-novhub.novarctech.com`).

---

## Golden Rules for Valid Comparisons

1. **Same network path for wall-clock timing comparisons:** Local NovApi over SSH tunnels (`dev-local`, HTTP/1.1) and deployed `dev` (Cloudflare, HTTP/2, in-VPC DB/OpenSearch) have completely different latencies.
   * **Request counts** (e.g., N+1 per-run requests vs. batched requests) compare validly across any target.
   * **Milliseconds/seconds** only compare fairly when **both** BEFORE (`main`) and AFTER (your branch) are captured on the **same** setup (`local` vs. `local`, `dev-local` vs. `dev-local`, or deployed `dev` before merge vs. deployed `dev` after redeploy).
2. **Identical dataset & settings:** Keep the same robot, pinned date range (never rely on Analytics' rolling "last 7 days" default), cache setting (`Disable cache` ticked), and capture method (never mix manual DevTools timings with Playwright timings in one comparison).
3. **Always scan raw traces before sharing:** Chrome Performance traces (`.json`) can capture `Authorization` headers, cookies, or JWTs. Always run `./trace-secret-scan.sh <trace.json>` before sharing or archiving.

---

## 1. Prepare Target Dataset & Secrets

All commands below run from `~/dev/scripts/novhub-local-stack`:
```bash
cd ~/dev/scripts/novhub-local-stack
```

### Target A: Local Stack (`--target local`)
Bring up OpenSearch, NovApi, and NovApp (`./opensearch.sh start && ./novapi.sh start && ./novapp.sh start`), verify `./brand-check.sh` passes (`NovAI` on both), and choose a dataset:

1. **Fast synthetic dataset (`perf-seed.sh` $\rightarrow$ index `novhub-local`):**
   ```bash
   ./perf-seed.sh seed
   ```
   Creates 10 robots (`PERF-TEST-900001`–`PERF-TEST-900010`, IDs `900001`–`900010`) $\times$ 2,000 runs and writes credentials for `hub106-perf-test@local.synthetic` to `.state/secrets/perf-test-user.secret` (`0600`). *(Ensure `OPENSEARCH_INDEX=novhub-local` in `~/dev/NovApi/.env`.)*
2. **Production ingester dataset (`perf-ingester-load.sh` $\rightarrow$ index `novhub-local-ingester`):**
   ```bash
   ./perf-ingester-seed.sh seed
   ./perf-ingester-load.sh \
     -template ~/dev/opensearch-ingester/internal/parser/testdata/hermit_v2_3_sample.json \
     -robot-id-start 910001 -robot-count 2 -runs-per-robot 500 -points-per-run 50
   ```
   Feeds synthetic Hermit V2 payloads through `~/dev/opensearch-ingester` (`OPENSEARCH_INDEX=novhub-local-ingester` in `~/dev/NovApi/.env`). Clean up later with `./perf-ingester-seed.sh remove`.

### Target B: Cloud-Local (`--target dev-local`)
1. Start Cloud-Local mode per [CLOUD-LOCAL-RUNBOOK.md](./CLOUD-LOCAL-RUNBOOK.md) (`./cloud-local.sh start --env dev`). *(Use `./cloud-local.sh restart --env dev` when switching git branches between BEFORE and AFTER.)*
2. If synthetic runs are needed on `novai-dev`, seed and verify robot count first via [CLOUD-SYNTHETIC-INGEST-RUNBOOK.md](./CLOUD-SYNTHETIC-INGEST-RUNBOOK.md) (`./perf-rank-robots.sh --target dev --robot-id 1555`).
3. Create `perf-targets.dev-local.env` from `perf-targets.dev.env`, pointing the URLs to localhost while keeping the exact same robot and date range:
   ```bash
   cp perf-targets.dev.env perf-targets.dev-local.env
   ```
   Set in `perf-targets.dev-local.env` (never put passwords in `.env` files):
   ```ini
   NOVAPP_URL=http://localhost:5173
   NOVAPI_URL=http://localhost:3000
   PERF_ROBOT_NAME=NovAI-1555
   PERF_RANGE_START=2024-10-01
   PERF_RANGE_END=2026-11-30
   ```
4. Reuse your existing `novai-dev` test-user secret (`.state/secrets/perf-test-user-dev.secret`) for `dev-local`:
   ```bash
   cp -p .state/secrets/perf-test-user-dev.secret .state/secrets/perf-test-user-dev-local.secret
   chmod 600 .state/secrets/perf-test-user-dev-local.secret
   ```

### Target C: Deployed Dev (`--target dev`)
Uses `perf-targets.dev.env` and `.state/secrets/perf-test-user-dev.secret` (`chmod 600`). If capturing a BEFORE baseline against deployed `dev`, verify your PR commits are not already merged/deployed first (`git branch -r --contains <sha>`).

---

## 2. Method A: Manual Chrome DevTools Capture (HAR + Raw JSON Trace)

### Standard Folder Layout for BEFORE/AFTER Runs
```bash
cd ~/dev/scripts/novhub-local-stack
RUN_DIR="$HOME/dev/presentations/novhub-local-stack/perf-results/run-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$RUN_DIR/before" "$RUN_DIR/after" "$RUN_DIR/reports"
echo "$RUN_DIR"
```

### Recording Steps (Repeat identically for `before/` and `after/`)
1. Open Chrome (no extensions) to your target URL (`http://localhost:5173` or `https://dev-novhub.novarctech.com`), sign in, open the target page (e.g., **Analytics** for `NovAI-1555` or `PERF-TEST-900001`), dismiss any *"What's New"* modal, and let initial load settle.
2. Open DevTools (`F12`) $\rightarrow$ **Network** tab:
   * Enable **Disable cache** and **Preserve log**.
   * Leave throttling set to **No throttling**.
   * Click **Clear network log** ($\oslash$).
3. Switch to **Performance** tab $\rightarrow$ click **Record** (circle icon).
   * *Important on Analytics:* Do **not** click "Start profiling and reload page" if testing a custom date range, because reloading resets Analytics to the last 7 days. Instead, click **Record**, then enter your pinned start/end date range (`YYYY-MM-DD` to `YYYY-MM-DD`) and press `Enter` (or reload only if testing default initial load).
   * *Note on row-click traffic:* Opening a row mounts `WeldInformation` with its own requests. Either record list-load alone, or export a separate HAR for row-click so traffic isn't conflated.
4. Wait until the table, pagination, and badges (e.g., QC status column) finish updating completely, then click **Stop** in the Performance tab.
5. **Save Raw Trace JSON:** Performance tab $\rightarrow$ click the down-arrow **Save profile** icon $\rightarrow$ save as `$RUN_DIR/<side>/analytics-performance.json`.
6. **Export Sanitized HAR:** Network tab $\rightarrow$ click the toolbar down-arrow **Export HAR** icon $\rightarrow$ select **"Export HAR (sanitized)"** / **"Save all as HAR with sanitized content"** (strips `Cookie` and `Authorization` headers) $\rightarrow$ save as `$RUN_DIR/<side>/analytics.har`.
7. **Scan Trace & Verify Sanitized HAR Immediately:**
   ```bash
   SIDE="before"   # or "after"
   ./trace-secret-scan.sh "$RUN_DIR/$SIDE/analytics-performance.json"
   jq '[.log.entries[]|.request.headers[]|select(.name|test("(?i)^(authorization|cookie)$"))]|length' "$RUN_DIR/$SIDE/analytics.har"
   ```
   **Expected:** `trace-secret-scan.sh` reports clean, and `jq` prints `0`. Delete and re-export if either fails.
8. **Record Provenance (`notes.txt`):**
   ```bash
   printf 'url: %s\nrange: %s\nnovapi_sha: %s\nnovapp_sha: %s\ncaptured: %s\n' \
     "http://localhost:5173/NovAI-1555/analytics" \
     "2024-10-01 to 2026-11-30" \
     "$(git -C ~/dev/NovApi rev-parse --short HEAD)" \
     "$(git -C ~/dev/novhub rev-parse --short HEAD)" \
     "$(date -u +%FT%TZ)" > "$RUN_DIR/$SIDE/notes.txt"
   ```

---

## 3. Method B: Automated Playwright Capture (`perf-capture.sh`)

One-time setup (if Playwright/Chromium is not yet installed):
```bash
./perf-setup.sh
```

### Single Automated Capture (`local`, `dev-local`, or `dev`)
```bash
# Local stack (uses perf-targets.env + .state/secrets/perf-test-user.secret)
./perf-capture.sh --target local --page analytics --out "$RUN_DIR/after-1"

# Cloud-Local stack (uses perf-targets.dev-local.env + .state/secrets/perf-test-user-dev-local.secret)
./perf-capture.sh --target dev-local --page analytics --out "$RUN_DIR/after-1"
```
Each run drives login, dismisses tour modals, applies `PERF_RANGE_START`/`PERF_RANGE_END` (required on non-local targets), clicks a detail row on `analytics`, writes `analytics.har`, `analytics-trace.zip`, and `analytics-metrics.json`, and builds `report.html`.

Inspect captured metrics:
```bash
jq '{date_range_used, list_usable_ms, detail_usable_ms, range_change_usable_ms, request_counts}' \
  "$RUN_DIR/after-1/analytics-metrics.json"
```

### Multi-Trial Loop (5 Trials Per Side for Statistical Confidence)
```bash
SIDE="before"   # then repeat with SIDE="after" after switching branches & restarting
TARGET="dev-local"
for i in 1 2 3 4 5; do
  [ -d "$RUN_DIR/${SIDE}-${i}" ] && continue
  ./perf-capture.sh --target "$TARGET" --page analytics --out "$RUN_DIR/${SIDE}-${i}" || break
done
```

*(For local-only automated sweeps and full suite runs, you can also use `./perf-sweep.sh` and `./perf-after.sh`—check `--help` on each.)*

---

## 4. Generating HTML Reports (`perf-report.sh`)

`perf-report.sh` generates a zero-dependency `report.html` that opens directly in any browser.

### Single-Run Report (with Optional Server & DB Slow-Log Breakdown)
On the **local** stack, you can optionally enable OpenSearch + Postgres slow-query logging before capturing to get a full `NovApi` vs. `OpenSearch` vs. `Postgres` time breakdown per endpoint:
```bash
./perf-slowlog.sh on
# ... perform capture ...
./perf-slowlog.sh off
```

Build the report using any combination of inputs you collected:
```bash
# Browser HAR + Raw DevTools JSON Trace:
./perf-report.sh \
  --har "$RUN_DIR/after/analytics.har" \
  --trace "$RUN_DIR/after/analytics-performance.json" \
  --out "$RUN_DIR/reports/after"

# Local Browser HAR + NovApi server log + local DB/OpenSearch container slow logs:
./perf-report.sh \
  --har "$RUN_DIR/after/analytics.har" \
  --novapi-log .state/novapi.log \
  --os-container os-local \
  --pg-container cloud_db_dev \
  --out "$RUN_DIR/reports/after-full-breakdown"
```

### Combined BEFORE vs. AFTER Comparison Report (`--compare`)

*Note:* `--before-trace` / `--after-trace` accept **raw Chrome DevTools `.json` traces only** (not Playwright's `analytics-trace.zip`). For Playwright trials, pass `--before-capture-analytics` / `--after-capture-analytics` `metrics.json` files instead.

**From Manual DevTools Captures:**
```bash
./perf-report.sh --compare \
  --out "$RUN_DIR/reports/before-vs-after" \
  --before-har-analytics "$RUN_DIR/before/analytics.har" \
  --after-har-analytics "$RUN_DIR/after/analytics.har" \
  --before-trace "$RUN_DIR/before/analytics-performance.json" \
  --after-trace "$RUN_DIR/after/analytics-performance.json"
```

**From 5-Trial Playwright Captures:**
```bash
./perf-report.sh --compare \
  --out "$RUN_DIR/reports/before-vs-after-trials" \
  --before-har-analytics "$RUN_DIR/before-1/analytics.har" \
  --after-har-analytics "$RUN_DIR/after-1/analytics.har" \
  --before-capture-analytics "$RUN_DIR/before-1/analytics-metrics.json" \
  --before-capture-analytics "$RUN_DIR/before-2/analytics-metrics.json" \
  --before-capture-analytics "$RUN_DIR/before-3/analytics-metrics.json" \
  --before-capture-analytics "$RUN_DIR/before-4/analytics-metrics.json" \
  --before-capture-analytics "$RUN_DIR/before-5/analytics-metrics.json" \
  --after-capture-analytics "$RUN_DIR/after-1/analytics-metrics.json" \
  --after-capture-analytics "$RUN_DIR/after-2/analytics-metrics.json" \
  --after-capture-analytics "$RUN_DIR/after-3/analytics-metrics.json" \
  --after-capture-analytics "$RUN_DIR/after-4/analytics-metrics.json" \
  --after-capture-analytics "$RUN_DIR/after-5/analytics-metrics.json"
```
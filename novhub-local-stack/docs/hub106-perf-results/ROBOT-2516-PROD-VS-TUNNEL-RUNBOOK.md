# Robot 2516: Prod Live Site vs. Tunneled-Prod — Capture & Compare Runbook

Purpose: measure how much the fixes already in `origin/main` but **not yet deployed to prod**
(see `PROD-LARGE-ROBOT-DIAGNOSIS.md`'s deploy-gap note — prod's live NovApi build is from
2026-07-31, 129 commits behind) actually change the Analytics experience for `2516`, prod's
largest robot (128,152 runs, 2025-11-03 to 2026-10-09). Owner captures HARs; agent analyzes
them and builds a comparative table. No code changes, no agent coordination.

## 1. Folder & naming

```bash
RUN_DIR=~/dev/presentations/novhub-local-stack/perf-results/prod-vs-tunnel-2516
mkdir -p "$RUN_DIR/live" "$RUN_DIR/tunnel"
```

Save each HAR under the matching environment folder, named by scenario:

| File | Scenario |
|------|----------|
| `default-range.har` | NovApp's own default date range (~1 week) |
| `month-range.har` | `2026-09-09` to `2026-10-09` (2516's real weld activity) |
| `concurrent-a.har`, `concurrent-b.har` | two simultaneous tabs, same login, `month-range` dates |

## 2. Capture (owner)

Same DevTools steps as every other HAR this project — Network tab, **Disable cache**,
**Preserve log**, **Export HAR (sanitized)** — see
`../network_trace_performance_capture_runbook.md` §2 for the exact clicks.

- **`live/`** — the real prod site, your own login, robot `2516`.
- **`tunnel/`** — `http://localhost:5173` via `cloud-local.sh start --env prod`, same robot,
  same date ranges.

Hand the agent the `$RUN_DIR` path (or tell it a file is ready and where) once captured.

## 3. Analysis (agent)

```bash
cd ~/dev/scripts/novhub-local-stack
python3 python/analyze_perf_run.py "$RUN_DIR/live"
python3 python/analyze_perf_run.py "$RUN_DIR/tunnel"
```

Each produces one `claude_perf_report.txt` in its folder (per-HAR endpoint summary + a
quick-comparison table across every HAR in that folder — see
`../ANALYZE-PERF-RUN-HOWTO.md`).

## 4. Comparative table (agent)

Build one table, scenario × environment, from both `claude_perf_report.txt` files:

| Scenario | Environment | Wall-clock | Request count | Status codes | Notes |
|----------|-------------|-----------|----------------|---------------|-------|
| default-range | live / tunnel | | | | |
| month-range | live / tunnel | | | | |
| concurrent (a+b) | live / tunnel | | | | |

## 5. Where it goes

Append a "Robot 2516: Live vs. Tunnel" subsection to `PROD-LARGE-ROBOT-DIAGNOSIS.md` with this
table, next to an explicit note that the two environments run different code (live = prod's
deployed build; tunnel = `origin/main`) — not a same-code timing comparison.

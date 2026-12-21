# Prod Large-Robot Load Diagnosis (Analytics page)

Living document: one capture per large prod robot, added as they're diagnosed. The method and
root-cause analysis are shared across robots (below); each robot gets its own dated subsection
under "Robot captures" with its own numbers. Don't duplicate the method/root-cause sections per
robot — only the per-robot result table, point density, and sources change.

## Method (same for every capture)

- **Env:** `prod` (`novai-prod`), via the local `cloud-local.sh --env prod` SSM tunnel (see
  `../prod_tunnel_access_runbook.md`) — NovApi/NovApp running locally (`http://localhost:3000`/
  `:5173`) against prod's real `novcloud-domain` OpenSearch and Aurora. Not a capture against
  the live prod website — confirm from the HAR itself: every request's host should be
  `localhost:3000`.
- **Page:** Analytics.
- **Capture:** browser DevTools HAR export.
- **Analyzed with:** `python/analyze_perf_run.py` → `claude_perf_report.txt` (same tool used
  for every other report in this folder).

## Root cause (applies to every large robot, not just one)

- **Confirmed from code** (NOVAPI HUB-123, read-only, `osRepo/queries.js` `getByRobotId`,
  lines ~172–330, `origin/main`): each `weld_run` page runs three searches against the same
  index — (A) the page's own list (summaries only), (B) a stats aggregation over the page's
  up-to-2000 `run_id`s, with 8 sub-aggregations (`live_voltage`, `live_amps`, `live_wfs`,
  `live_travel_speed`, weave frequency/amplitude, root opening, `arc_time`) that reads **every
  point document of those runs**, and (C) a files search in 2000-`run_id` chunks. B and C start
  after A, in parallel with each other. By structure, B reads the most documents and is the
  expected dominant cost — unmeasured in isolation as of this writing.
- **Not behind any timeout or limiter:** this path uses the default OpenSearch client call, no
  30s limit, and is not behind HUB-174's `weld_stats` limiter. That's why requests here come
  back as slow `200`s rather than the test environment's exact-30000ms `TimeoutError` pattern
  (API-5, tracker HUB-123) — a different mechanism.
- **Prod's OpenSearch cluster itself is not capacity-constrained** the way test was: AWS
  Console, `novcloud-domain`, `0 Active insights` (Last 30 days), status Green, 2 nodes — see
  `../prod_aws_specs_check_runbook.md`'s "Check prod's OpenSearch Cluster Insights" scenario.
  This is a cluster-level fact, not per-robot — it doesn't need rechecking for each new robot
  unless something changes.
- **Cost scales with runs-per-page × points-per-run**, i.e. how much data search (B) has to
  aggregate per page (up to 2,000 runs × that robot's own points/run). This is prod-scale,
  real-data confirmation of **SUSPECTS.md suspect #2** ("Weld run list: stats aggregation plus
  file lookup" — confirmed from code), not a new mechanism. Each robot capture below measures
  its own points/run to show where it falls on that scale.

## Is there anything we can do (open — not decided, no fix implemented)

1. Confirm, don't assume, that search (B) dominates: time the three searches separately
   (read-only script, same filters) against prod or test data. NOVAPI HUB-123 suggested this;
   not yet done.
2. Whether the frontend needs the full all-time history eagerly and sequentially before the
   page is usable, versus e.g. the visible range first with stats paginated lazily — a
   NovApp/NovApi product and code decision, out of scope for this repo to propose a fix for.
3. Whether `per_page` should be tuned (smaller/more parallel pages, or larger/fewer) — needs
   real measurement, not a guess.

## Robot captures

### Robot 2528 — 2026-12-21

- **Runs:** 21,955 (per `../prod_aws_specs_check_runbook.md`'s robot table).
- **HAR:** `analytics-u2528-21955elements.har` (50,086,115 bytes, 81 entries, span
  `2026-12-21T17:33:28.169Z` → `17:35:43.884Z`). Host confirmed `localhost:3000`.

| | |
|---|---|
| Total page wall-clock | 135.7s |
| HTTP status | all 81 requests `200` — no errors |
| `weld_run` list (14 requests) | `total=125319.2ms` — **92% of the whole load** |
| ...of which, full-history pagination (11 sequential `search_after` pages, `per_page=2000`) | each page **10.3–15.5s**, almost entirely server `wait` (2–8ms client-side `blk`) |
| `weld_stats/batch` (11 requests) | `total=40250.5ms`, max 6379.5ms/call |
| `downtime` (1 request) | `11431.0ms`, 2.3MB payload |
| `weld_test_reports/batch` / `weld_config_associations/batch` | sub-second each — not a factor |

`rows=21925, reported_total=10000, ended_cleanly=True` — the pagination completes correctly, it
is simply slow one page at a time.

**Point density** (read-only `_count` queries, through the live prod tunnel, against
`weld-data-stream`): 21,955 run summaries, **39,435,045** point documents with `arc_time` —
**≈1,796 points/run**. Same order of magnitude as HUB-106's synthetic frozen dataset
(3,000 points/run), and about **15× denser than test's robot 1555** (≈117 points/run —
2,609,280 arc_time docs / 22,287 summaries, per NOVAPI HUB-123). So this robot is not a lighter
case than what HUB-106 already modeled — each `weld_run` page's stats aggregation here is
touching roughly 2,000 runs × 1,796 points ≈ **3.6M point documents per page**, consistent with
the observed 10–15s/page.

Sources:
- HAR: `~/dev/presentations/novhub-local-stack/perf-results/prod-server/analytics-u2528-21955elements.har`
- Report: `~/dev/presentations/novhub-local-stack/perf-results/prod-server/claude_perf_report.txt`
- Code: NOVAPI HUB-123 (cross-session answer), `osRepo/queries.js` ~172–330, `origin/main`.

### Robot 2525 — 2026-12-21

- **Runs:** 30,676 (per `../prod_aws_specs_check_runbook.md`'s robot table).
- **HAR:** `analytics-u2525.har` (72,149,035 bytes, 114 entries, span
  `2026-12-21T17:54:43.905Z` → `17:58:11.458Z`). Host confirmed `localhost:3000`.

| | |
|---|---|
| Total page wall-clock | 207.6s |
| HTTP status | all 114 requests `200` — no errors |
| `weld_run` list (20 requests) | `total=219010.1ms` — **more than the whole wall-clock** (peak concurrency 4, so this alone saturates nearly the entire load) |
| ...of which, full-history pagination (16 sequential `search_after` pages, `per_page=2000`) | each page **9.5–24.2s**, almost entirely server `wait`, `sum_time=190201.0ms` |
| `weld_stats/batch` (16 requests) | `total=57503.2ms`, max 4401.7ms/call |
| `downtime` (1 request) | `22465.4ms`, 2.275MB payload |
| `weld_test_reports/batch` (61 requests) / `weld_config_associations/batch` (16 requests) | sub-second each — not a factor |

`rows=30441, reported_total=10000, ended_cleanly=True` — close to this robot's real 30,676 runs
(small drift expected between the robot table's count date and this capture's).

**Point density** (read-only `_count`, through the live prod tunnel): 30,676 run summaries,
**53,291,858** point documents with `arc_time` — **≈1,737 points/run**. In the same band as
robot 2528 (≈1,796/run) — both prod large robots sit close together, well above test's robot
1555 (≈117/run) and the same order of magnitude as HUB-106's synthetic dataset (3,000/run).

Sources:
- HAR: `~/dev/presentations/novhub-local-stack/perf-results/prod-server/analytics-u2525.har`
- Report: `~/dev/presentations/novhub-local-stack/perf-results/prod-server/claude_perf_report.txt`
- Code: NOVAPI HUB-123 (cross-session answer), `osRepo/queries.js` ~172–330, `origin/main`.

### Robot 2524 — 2026-12-21 — ⚠ different finding: real `503` failures, not just slow

- **Runs:** 33,777 (per `../prod_aws_specs_check_runbook.md`'s robot table) — the largest of
  the three robots captured so far.
- **HAR:** `analytics-u2524.har` (82,477,600 bytes, 143 entries, span
  `2026-12-21T18:05:37.060Z` → `18:12:30.404Z`, **6m53s, and still failing at the end of the
  capture** — this is not a completed page load like 2528/2525). Host confirmed `localhost:3000`.

Unlike 2528/2525 (slow but every request `200`), this capture shows **real failures**:

| | |
|---|---|
| `weld_stats/batch` — `503` | **20 requests**, `total=436209.6ms`, max 33282.7ms, `resp_err={"error":"service unavailable"}` on every one |
| `weld_stats/batch` — `200` | 17 requests, `total=145519.3ms`, max 36630.7ms |
| `weld_run` list (21 requests) | `total=348495.2ms`, max 34558.5ms — same pagination pattern as the other two robots, just slower (largest robot) |
| `downtime` (1 request) | `12767.9ms`, 2.27MB payload |

Two specific chunks were retried repeatedly and **never succeeded inside the capture window**:
`hash=153c0e34` (`run_ids=2000`, range `90357319..92126445`) and `hash=6499b204`
(`run_ids=1500`, range `92126483..92837184`) — both failing every retry from `18:11:03.603Z`
through the last entry at `18:12:30.404Z`, each retry itself taking 19–30s before failing. Other
chunks for the same robot (e.g. `hash=477a163b`, `hash=faebd480`) failed several times and then
eventually succeeded. This is chunk-specific, not a blanket outage — some chunks fail
persistently while siblings for the same robot, same load, recover.

**Point density** (read-only `_count`, through the live prod tunnel): 33,777 run summaries,
**57,553,752** point documents with `arc_time` — **≈1,704 points/run**, same band as 2528/2525.
2524 being the biggest robot of the three (most runs) is consistent with it being the one that
actually trips failures rather than just running slow — more concurrent heavy aggregations
(peak concurrency 4, each over up to 2000 runs × ~1,700 points) against the same 2-node cluster.

**Confirmed cause** (NOVAPI HUB-123 code read + SCRIPT HUB-123 log check, local
`cloud-local-novapi.log` for this capture): `{"error":"service unavailable"}` is **NovApi's own
concurrency limiter**, not OpenSearch — `routes/api/v2/users.js`, the `weld_stats/batch` route's
`busyCode` branch (`origin/main` ~797–803). An OpenSearch-side error (timeout, circuit breaker,
rejection) returns `500`/`{"error":"something went wrong"}`, never `503` — a different message
than HUB-168's `CredentialsProviderError` or tracker item API-1's generic 500s. Every `busy` line
logged during this capture is `QUEUE_TIMEOUT` (a search waited 15s for a free concurrency slot),
never `QUEUE_FULL` or `DEADLINE`:
```
[2026-12-21T18:05:36.528Z] weld_stats/batch busy (QUEUE_TIMEOUT) robot=2524 run_ids=1736
```
**Mechanism:** one `weld_stats/batch` request for 2000 `run_id`s is **40 individual searches**;
this (local, single-process) NovApi's concurrency budget is 20 at a time. Peak browser
concurrency of 4 simultaneous requests can queue up to 160 searches against that 20-slot budget;
each search takes 10–30s at this robot's ~1,700 points/run, so queued searches routinely wait
past the 15s timeout. HUB-174 (stashed, undeployed) would right-size the limiter's divisor to
the real instance count, but would **not** make individual searches faster — the per-search cost
at this point density is the larger, separate issue, same root cause as the `weld_run` slowness
above. Caveat: this capture ran a single local NovApi process (limit 20); real prod runs 2
instances (also 20 each — 40 of the HUB-174 80-budget).

Sources:
- HAR: `~/dev/presentations/novhub-local-stack/perf-results/prod-server/analytics-u2524.har`
- Report: `~/dev/presentations/novhub-local-stack/perf-results/prod-server/claude_perf_report.txt`

### Robot 2516 — 2026-12-21 — live prod site vs. this repo's tunnel (`origin/main`)

Unlike the three captures above (all taken through the tunnel, against the locally-run
checkout), this is a deliberate two-environment comparison: the real live prod site
(`https://novhub.novarctech.com/NovAI-2516/analytics`, prod's actual **deployed** NovApi
build) against this repo's `cloud-local.sh --env prod` tunnel (`origin/main`). Per the
confirmed deploy-gap finding (see Root cause / Notes), these are two **different** code
states, not a same-code environment comparison — prod's live build is from 2026-07-31, 129
commits behind `origin/main`, missing PR #124 (the batching fix) and PR #125 (the
stopping-a-search-crashes-NovApi fix) entirely.

- **Runs:** 128,152 (per `../prod_aws_specs_check_runbook.md`'s robot table — the largest
  prod robot known).
- **Point density** (read-only `_count`, through the live prod tunnel): 128,152 run
  summaries, **204,665,341** point documents with `arc_time` — **≈1,597 points/run**, same
  band as 2528/2525/2524.
- **Date-range caveat:** the live captures used an explicit anchor range
  (`2026-09-09`→`2026-10-09`, 2516's actual latest-activity month). The tunnel's single-session
  capture auto-resolved (NovApp's own default-range lookback logic) to `2026-10-09`→`2026-11-09`
  instead — a different specific window, not the same days. Both are "2516's final real month
  of activity," similar order of magnitude, but not pixel-identical ranges — noted here rather
  than presented as an exact match.
- **Concurrency caveat:** two simultaneous live-site sessions were captured (same login, two
  tabs). The equivalent on the tunnel was **not capturable** — a single tunnel-side month load
  finishes in ~2.7s, too fast to open a second tab before the first finished. This asymmetry is
  itself a finding (see Verdict below), not a gap in the test.

| Scenario | Environment | Total API calls | `weld_test_reports` status breakdown | Wall-clock span | Batch endpoints used? |
|---|---|---|---|---|---|
| 1-week (no data in range) | Live | 10 | — (`weld_run`/`downtime` only) — **all 10/10 failed with `net::ERR_FAILED` (status 0)**, captured mid-overload from the concurrent session below | ~0.1s | no |
| 1-week (no data in range) | Tunnel | 5 | — (`weld_run`/`downtime` only) — all 5/5 `200`, 0 rows | ~0.001s (parallel) | no |
| 1-month, single session | Live | 12,712 | 5,613 `200` / 6,013 aborted (`0`) / 1,052 `500` — **55.7% of `weld_test_reports` calls failed** | ~82s captured | no — `weld_test_reports/batch` peak concurrency 0 |
| 1-month, single session | Tunnel | 8 | all `200`, 413 real rows returned | ~2.7s | yes — one `weld_stats/batch` + one `weld_test_reports/batch` + one `weld_config_associations/batch` call, each <400ms |
| 1-month, concurrent session A | Live | 20,155 | 859 `200` / 18,053 aborted (`0`) / 954 `403` / 248 `500` — **95.7% failed** | ~6m24s captured, still ongoing | no |
| 1-month, concurrent session B | Live | 13,608 | 4,500 `200` / 7,737 aborted (`0`) / 694 `403` / 656 `500` — **66.9% failed** | ~63s captured | no |
| 1-month, concurrent (2 tabs) | Tunnel | — | not capturable — single-session load finishes in ~2.7s, too fast to overlap a second tab | — | — |

**Verdict on "the batch endpoint should have fixed it"** (owner's stated expectation): **Not
confirmed — and not yet testable the way originally planned.** The tunnel side (which has the
batch endpoint, `origin/main`) is clean: 0 failures, real batching, ~2.7s total. The live side
(lacking batching entirely — confirmed above, `weld_test_reports/batch` peak concurrency is 0
in every live HAR) shows 55.7%–95.7% individual-request failure, worse under concurrency. This
is consistent with the deploy gap being the dominant cause of what real users see today — but
because a concurrent-session load could never be captured on the tunnel (too fast to reproduce
manually), this data **cannot yet distinguish** "the live site's problem is purely the missing
batching/crash fixes" from "the shared-concurrency-limiter contention (2524's confirmed
`QUEUE_TIMEOUT` mechanism) would still show up once batching is deployed, under real concurrent
load." Both are true causes that could coexist; this capture only confirms the first.

Sources:
- Live HARs: `~/dev/presentations/novhub-local-stack/perf-results/prod-vs-tunnel-2516/live/`
- Tunnel HARs: `~/dev/presentations/novhub-local-stack/perf-results/prod-vs-tunnel-2516/tunnel/`
- Reports: `claude_perf_report.txt` in each of the above.
- Runbook: `ROBOT-2516-PROD-VS-TUNNEL-RUNBOOK.md`.

## Across robots (updated as captures are added)

| Robot | Runs | Points/run | Total page time | `weld_run` time | Notes |
|---|---|---|---|---|---|
| 2528 | 21,955 | ≈1,796 | 135.7s | 125.3s (92%) | first capture, 2026-12-21 — completed clean, all `200` |
| 2525 | 30,676 | ≈1,737 | 207.6s | 219.0s (>100%, peak concurrency 4) | 2026-12-21 — completed clean, all `200` |
| 2524 | 33,777 | ≈1,704 | not completed — capture ends at 6m53s, still failing | 348.5s (21 reqs) | 2026-12-21 — **20× real `503` on `weld_stats/batch`**, 2 chunks never recovered in-window |
| 2516 | 128,152 | ≈1,597 | live: 1min–6m24s, mostly failing; tunnel: ~2.7s, clean | — | 2026-12-21 — **live vs. tunnel comparison**, two different code states (see subsection above) |

## Notes

- Each robot entry is a single capture, not a before/after comparison. No code change has been
  made or proposed for any of them.
- Point-count queries are read-only `_count` calls against prod's real `weld-data-stream`
  index, run through the already-open SSM tunnel (`cloud-tunnel.sh open --env prod`); nothing
  is modified.
- Tracker: HUB-123 `PERF-3` (open, for owner) — update its note as new robots are added here
  rather than opening a new tracker item per robot, unless a capture turns up a genuinely
  different mechanism.

## Cross-references

- `SUSPECTS.md` suspect #2 (the shared root cause).
- `../prod_aws_specs_check_runbook.md` (robot table, Cluster Insights scenario).
- `../prod_tunnel_access_runbook.md` (how every capture's tunnel is set up).
- `dev_test_opensearch_capacity_diagnosis_runbook.md` (API-5, the different test-environment
  mechanism this diagnosis rules out for prod).

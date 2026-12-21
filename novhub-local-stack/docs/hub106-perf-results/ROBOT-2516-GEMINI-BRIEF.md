# Brief: Robot 2516 — Live Prod vs. Our Tunneled Code — Performance Comparison

## What to build

A polished presentation (Google Slides/Docs) comparing the real, live production Analytics
page against this team's own code (not yet deployed to production), using one real production
robot's data. Audience: internal stakeholders deciding on a production deployment. Tone:
factual, data-forward, confident but honest — this is a measured improvement, not a claim of
perfection. Close with a plain statement that performance work continues; this is one milestone,
not a finish line.

## The one sentence that explains the whole comparison

Two different code builds were tested against the exact same production robot and data:
**"Live"** is production's currently-deployed Analytics backend. **"Tunnel"** is this team's
current code, connected directly to the same production database, running locally. The
difference you see below is the effect of the fixes already written and tested, but not yet
shipped to production.

## Test subject

- **Robot:** `NovAI-2516`, production's largest robot on record.
- **Scale:** 128,152 total weld runs; ≈1,597 data points per run (≈205 million data points
  total for this one robot).
- **Why this robot:** largest real dataset available, so it's the clearest stress case for
  page performance.

## Scenarios tested (both environments, same robot, same data)

1. **1-week view** — a date range with no data in it (a lightweight/empty-result control).
2. **1-month view** — the robot's actual period of real activity, single browser session.
3. **1-month view, two concurrent sessions** — same login, two browser tabs open at once,
   reproducing a real reported symptom: a second session struggling or failing to load while
   the first is active.

## The data (use exactly these numbers — do not estimate or round further)

| Scenario | Environment | Total API calls | Result | Wall-clock |
|---|---|---|---|---|
| 1-week (empty range) | Live (production) | 10 | **All 10 failed** (`net::ERR_FAILED` — no response at all) | ~0.1s |
| 1-week (empty range) | Tunnel (our code) | 5 | All 5 succeeded, correctly empty | <0.01s |
| 1-month, single session | Live (production) | 12,712 | 5,613 succeeded / 6,013 got no response / 1,052 server errors — **55.7% of data requests failed** | ~82s (page still not done) |
| 1-month, single session | Tunnel (our code) | 8 | **All 8 succeeded**, real data returned | ~2.7s |
| 1-month, two concurrent sessions — session A | Live (production) | 20,155 | 859 succeeded / 18,053 no response / 954 forbidden / 248 server errors — **95.7% failed** | ~6m24s |
| 1-month, two concurrent sessions — session B | Live (production) | 13,608 | 4,500 succeeded / 7,737 no response / 694 forbidden / 656 server errors — **66.9% failed** | ~63s |
| 1-month, two concurrent sessions | Tunnel (our code) | n/a | Could not be tested — our code finishes in ~2.7s, too fast to even open a second tab before it's done | n/a |

## The one structural fact behind all of it

Production today makes **one individual network request per weld run** to build the Analytics
page (thousands of requests for a robot this size). Our code makes **three batched requests
total**, regardless of robot size. This is the single biggest visual/explanatory opportunity —
consider a simple "before: thousands of individual requests" vs. "after: 3 batched requests"
graphic.

## Suggested charts (pick what renders best in Slides/Docs — don't need all of these)

1. **Failure rate bar chart** — one bar per scenario (1-week, 1-month single, 1-month
   concurrent A, 1-month concurrent B), Live vs. Tunnel side by side. Tunnel bars are at or
   near 0% in every case; live bars range 55.7%–95.7% (except the empty 1-week control, where
   live is 100% failed for an unrelated reason — note separately, don't conflate with the
   data-request failures above).
2. **Wall-clock time comparison** — log scale recommended (live ranges from ~1 minute to over
   6 minutes; tunnel is consistently ~3 seconds or less).
3. **Request count / batching illustration** — individual requests (live, thousands) vs.
   batched requests (tunnel, 3 total), for the 1-month scenario.
4. **Status code breakdown** (stacked bar or table) — success / no-response / forbidden / server
   error, per scenario, per environment.

## Honest caveats to state plainly in the deck (do not omit)

- The two environments were tested on slightly different exact date windows within the same
  real activity period (both "the robot's final real month of activity," not the identical
  calendar days) — noted for rigor, does not change the conclusion.
- Concurrent-session load could not be reproduced on our own code because it completes too
  quickly to overlap manually — this is itself a positive data point, but it means we cannot
  yet directly prove our fixes fully solve the concurrent-session failure under real contention,
  only that the individual-request failures and missing batching are solved.
- This is one robot, one day's capture — a strong, real-world case, not a statistical study
  across all robots.

## What NOT to include

- No other robots, no other historical investigation, no internal ticket numbers, no mention of
  other unrelated findings or tooling. This report is scoped to robot 2516, live vs. tunnel,
  only.

## Closing message for the deck

The fixes measurably solve the two biggest production symptoms seen today — individual
requests failing/timing out, and the page effectively not loading for large robots. Performance
work is ongoing; this is a significant, measured step, not a final state.

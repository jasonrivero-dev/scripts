# analyze_perf_run.py: how to read a HAR + Trace capture

Turns one directory of Chrome DevTools capture files (`.har` network exports, `Trace-*.json`
performance traces) into a single sanitized text report. Read-only: it only reads the capture
files already in that directory and writes one new file, `claude_perf_report.txt`, back into
the same directory - it never touches AWS, NovApi, NovApp, or the files it reads.

This document covers what each section of that report means. For how to actually *capture*
the `.har`/`Trace-*.json` files it reads, see
`docs/network_trace_performance_capture_runbook.md` - that's a different, earlier step; this
tool only analyzes what that one produces.

## Running it

```bash
cd ~/dev/scripts/novhub-local-stack
python3 python/analyze_perf_run.py /path/to/your/capture/dir
```

The directory argument is optional and defaults to a specific past run's path hardcoded in the
script (`DEFAULT_DIR`) - always pass your own directory explicitly rather than relying on that
default. It globs `*.har` and `Trace-*.json` directly inside that one directory (not
recursive) - a capture directory can hold any number of each (for example a BEFORE and an
AFTER `.har`, or several trace runs) and every one gets its own section plus a row in the
quick-comparison tables.

**Expected:** `Wrote sanitized report: <dir>/claude_perf_report.txt (<N> lines)`. If neither
file type is found, it exits with "No .har or Trace-*.json files found in `<dir>`" and writes
nothing.

Run `python3 python/analyze_perf_run.py --help` for the same summary at the command line.

## Report sections

### Quick comparison tables

If there's more than one `.har` or trace file, a table at the top lets you compare runs at a
glance before reading any single file's full section: `API` calls, `Peak` (overall peak
in-flight concurrency - see below), `WR_Dups` (duplicate `weld_run` requests), `Batch_200`/
`Batch_500`/`Batch_0` (batch-endpoint response counts by status, `0` meaning the browser
never got a response at all - aborted/timed out), and `Max_IDs` (the largest `run_ids` array
seen in any batch request body). The trace table is `Dur(s)`, `LT>50ms` (count of long
main-thread tasks), `Max(ms)`/`Sum(ms)` of those tasks, and console-error count.

### ENDPOINT SUMMARY (per HAR)

Every distinct `(method, path, status)` triple under `/api/`, sorted by call count, with
total/max/average time and total response bytes. This is the first place to look for "what's
slow" or "what's erroring" in a single capture.

### PEAK IN-FLIGHT CONCURRENCY (per HAR)

How many requests were open on the wire at the same instant, at most - an overall number, and
the same number for four specific endpoints the dashboard load is known to hammer:
`weld_run` (GET, excluding `/weld_run_files` and any `/batch` path), `weld_stats/batch`,
`weld_config_associations/batch`, and `weld_test_reports/batch` (all three POST). This is the
metric HUB-106 added peak-concurrency targets against.

Two things about how it's computed:

- It's a sweep over each request's `[start, start+time)` interval from the HAR's own
  `startedDateTime`/`time` fields - not a sample or an estimate, an exact max-overlap count.
- `OPTIONS` preflight requests are excluded from every count here, overall and per-endpoint.
  Each real GET/POST already has its own matching preflight 1:1; counting both would make one
  in-flight call look like two. This matches how the original hand-derived 2026-11-18 analysis
  counted them, so numbers stay comparable across that boundary.

### WELD_RUN RANGES & DUPLICATES (per HAR)

Groups every `weld_run` request by its `start`/`end` query-param pair (one group per distinct
date range the dashboard paged through), showing how many requests hit that range, how many
were a true first page (`page1`, i.e. no `search_after` on the request), total rows returned,
the `total` the backend reported, and whether paging ended cleanly (no `search_after` left on
the last page). The duplicates line above it flags any exact URL (path + query string) that
was requested more than once - a real sign of redundant fetching, not just paging.

### CHRONOLOGICAL API REQUESTS (per HAR)

Every `/api/` request in time order, with method/status/timing and path+query. For a batch
POST, it also decodes the request body's `run_ids` into `run_ids=<count> uniq=<count>
range=<min>..<max> hash=<first 8 hex chars of an md5 of the sorted id list>` - the `hash` is
there so you can tell at a glance whether two requests sent the exact same set of run IDs
without diffing the full lists by eye. For responses with a JSON body, it adds whichever of
`data_len`/`total`/`search_after`/`resp_err` are present.

### Trace sections (per `Trace-*.json`)

Long main-thread tasks (`RunTask` events over 50ms on the renderer's main thread - `
CrRendererMain`, identified by its own `thread_name` metadata event, not by thread id alone,
since that can be reused across processes), the 10 longest of those with their offset from the
trace's own start, per-category totals for nine fixed categories (`FunctionCall`,
`FireAnimationFrame`, `MinorGC`, `MajorGC`, `EvaluateScript`, `UpdateLayoutTree`, `Layout`,
`Paint`, `TimerFire`), and a tally of `ConsoleMessage::Error` events by message text - real
console errors during the capture, not request failures (those are in the HAR section).

## Sanitization

The report explicitly states what it leaves out: no auth headers, cookies, tokens, IPs,
`cf-ray`, `report-to`, or raw request/response payload bodies - only counts, sizes, timings,
and the specific decoded fields named above (`run_ids`, `total`, `search_after`, etc.). This
is what makes the output safe to paste into a peer session or a report without an extra
secret-eyeball pass - but still do one before relaying it further, same as any other tool's
output in this repo.

## Not decided here

- The four peak-concurrency endpoints and the long-task 50ms threshold are fixed in the
  script, not flags - whether to make either configurable isn't decided here.
- Whether `analyze_perf_run.py` should gain a `-h`/`--help` flag, consistent with every other
  script in this repo, isn't decided here - flagged, not fixed, as part of this documentation
  pass.

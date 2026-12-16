#!/usr/bin/env python3
"""
Sanitize and summarize Chrome DevTools HAR + Performance Trace JSON files
into a single Claude-ready text report with full source paths.
"""

import glob
import hashlib
import json
import os
import sys
from collections import Counter
from datetime import datetime
from urllib.parse import urlparse

DEFAULT_DIR = "/home/jasonrivero/dev/presentations/novhub-local-stack/perf-results/run-20261211T184727Z/after"

# Peak in-flight concurrency, per endpoint - (label, method, predicate on request URL).
# OPTIONS preflights are excluded - each real GET/POST has its own, and counting both would
# double a slot that's really one in-flight call (matches the hand-derived 2026-11-18 analysis,
# which counted them separately).
PEAK_CONCURRENCY_ENDPOINTS = [
    ("weld_run", "GET", lambda u: "/weld_run" in u and "/weld_run_files" not in u and "/batch" not in u),
    ("weld_stats/batch", "POST", lambda u: "/weld_stats/batch" in u),
    ("weld_config_associations/batch", "POST", lambda u: "/weld_config_associations/batch" in u),
    ("weld_test_reports/batch", "POST", lambda u: "/weld_test_reports/batch" in u),
]


def _request_interval_ms(e):
    """(start, end) in epoch ms, from a HAR entry's startedDateTime + time."""
    start = datetime.fromisoformat(e["startedDateTime"].replace("Z", "+00:00")).timestamp() * 1000
    return start, start + e["time"]


def _peak_concurrency(intervals):
    """Max number of (start, end) intervals overlapping at once (sweep line)."""
    events = sorted(((s, 1) for s, _ in intervals), key=lambda x: x) + \
        sorted(((e, -1) for _, e in intervals), key=lambda x: x)
    events.sort(key=lambda x: (x[0], x[1]))  # ties: an ending request frees its slot before a new one takes it
    peak = cur = 0
    for _, delta in events:
        cur += delta
        peak = max(peak, cur)
    return peak


def analyze_har(har_path: str):
    with open(har_path, "r", encoding="utf-8") as f:
        entries = json.load(f).get("log", {}).get("entries", [])

    api = [e for e in entries if "/api/" in e["request"]["url"]]
    starts = [e["startedDateTime"] for e in api]

    # Endpoint summary
    by_path = {}
    for e in api:
        path = urlparse(e["request"]["url"]).path
        key = (e["request"]["method"], path, e["response"]["status"])
        by_path.setdefault(key, []).append(e)

    # weld_run ranges & duplicates
    wr_urls = Counter()
    wr_ranges = {}
    for e in api:
        if "/weld_run" not in e["request"]["url"]:
            continue
        parsed = urlparse(e["request"]["url"])
        wr_urls[parsed.path + ("?" + parsed.query if parsed.query else "")] += 1
        qs = {p["name"]: p["value"] for p in e["request"].get("queryString", [])}
        rk = f"{qs.get('start')} -> {qs.get('end')}"
        rbody = {}
        rt = e["response"].get("content", {}).get("text")
        if rt:
            try:
                rbody = json.loads(rt)
            except Exception:
                pass
        wr_ranges.setdefault(rk, []).append({
            "rows": len(rbody.get("data", [])) if isinstance(rbody.get("data"), list) else 0,
            "total": rbody.get("total"),
            "has_next": bool(rbody.get("search_after")),
            "is_p1": "search_after" not in qs,
            "time": e["time"],
        })

    # Batch stats
    batch_500 = sum(1 for e in api if "/batch" in e["request"]["url"] and e["response"]["status"] == 500)
    batch_err0 = sum(1 for e in api if "/batch" in e["request"]["url"] and e["response"]["status"] == 0)
    batch_200 = sum(1 for e in api if "/batch" in e["request"]["url"] and e["response"]["status"] == 200)
    max_run_ids = 0
    for e in api:
        pt = e["request"].get("postData", {}).get("text")
        if pt:
            try:
                b = json.loads(pt)
                if isinstance(b.get("run_ids"), list):
                    max_run_ids = max(max_run_ids, len(b["run_ids"]))
            except Exception:
                pass

    dups = {u: c for u, c in wr_urls.items() if c > 1}

    # Peak in-flight concurrency - overall, and per endpoint. OPTIONS preflights excluded
    # throughout (see PEAK_CONCURRENCY_ENDPOINTS) - they track their own GET/POST 1:1 and
    # counting both would double what is really one in-flight call.
    api_non_preflight = [e for e in api if e["request"]["method"] != "OPTIONS"]
    peak_overall = _peak_concurrency([_request_interval_ms(e) for e in api_non_preflight])
    peak_by_endpoint = {
        label: _peak_concurrency([
            _request_interval_ms(e) for e in api
            if e["request"]["method"] == method and pred(e["request"]["url"])
        ])
        for label, method, pred in PEAK_CONCURRENCY_ENDPOINTS
    }

    summary = {
        "file": os.path.basename(har_path),
        "path": har_path,
        "bytes": os.path.getsize(har_path),
        "api_calls": len(api),
        "wr_dups": len(dups),
        "peak_overall": peak_overall,
        "batch_200": batch_200,
        "batch_500": batch_500,
        "batch_err0": batch_err0,
        "max_run_ids": max_run_ids,
    }

    lines = []
    lines.append("=" * 80)
    lines.append(f"HAR FILE   : {har_path}")
    lines.append(f"Size       : {os.path.getsize(har_path):,} bytes | API calls: {len(api)} (total entries: {len(entries)})")
    if starts:
        lines.append(f"Time span  : {min(starts)} -> {max(starts)}")
    lines.append("-" * 80)

    lines.append("ENDPOINT SUMMARY:")
    for (method, path, status), lst in sorted(by_path.items(), key=lambda x: -len(x[1])):
        times = [x["time"] for x in lst]
        sizes = [x["response"]["content"].get("size", 0) for x in lst]
        lines.append(
            f"  {len(lst):3d}x  {method:4s} {status:3d}  {path:<56} "
            f"total={sum(times):8.1f}ms  max={max(times):7.1f}ms  avg={sum(times)/len(times):7.1f}ms  bytes={sum(sizes):,}"
        )

    lines.append(f"\nPEAK IN-FLIGHT CONCURRENCY: overall={peak_overall}")
    for label, _method, _pred in PEAK_CONCURRENCY_ENDPOINTS:
        lines.append(f"  {label:<32} peak={peak_by_endpoint[label]}")

    lines.append("\nWELD_RUN RANGES & DUPLICATES:")
    lines.append(f"  total={sum(wr_urls.values())}, unique={len(wr_urls)}, duplicates={len(dups)}")
    for u, c in dups.items():
        lines.append(f"  DUP {c}x: {u}")
    for rk, pages in wr_ranges.items():
        lines.append(
            f"  {rk}: {len(pages)} reqs (page1={sum(p['is_p1'] for p in pages)}), "
            f"rows={sum(p['rows'] for p in pages)}, reported_total={pages[0]['total']}, "
            f"ended_cleanly={not pages[-1]['has_next']}, sum_time={sum(p['time'] for p in pages):.1f}ms"
        )

    lines.append("\nCHRONOLOGICAL API REQUESTS:")
    for i, e in enumerate(api, 1):
        req, res = e["request"], e["response"]
        parsed = urlparse(req["url"])
        path_q = parsed.path + (f"?{parsed.query}" if parsed.query else "")
        t = e["timings"]
        err = f" err={res.get('_error')}" if res.get("_error") else ""

        req_info = ""
        post_text = req.get("postData", {}).get("text")
        if post_text:
            try:
                body = json.loads(post_text)
                if isinstance(body.get("run_ids"), list):
                    ids = body["run_ids"]
                    h = hashlib.md5(json.dumps(sorted(ids)).encode()).hexdigest()[:8]
                    req_info = f"run_ids={len(ids)} uniq={len(set(ids))} range={min(ids)}..{max(ids)} hash={h}"
                elif isinstance(body.get("runs"), list):
                    req_info = f"runs={len(body['runs'])}"
            except Exception:
                req_info = f"body_len={len(post_text)}"

        resp_info = ""
        resp_text = res.get("content", {}).get("text")
        if resp_text:
            try:
                rb = json.loads(resp_text)
                if isinstance(rb, dict):
                    parts = []
                    if "data" in rb and isinstance(rb["data"], (list, dict)):
                        parts.append(f"data_len={len(rb['data'])}")
                    if "total" in rb:
                        parts.append(f"total={rb['total']}")
                    if "search_after" in rb:
                        parts.append(f"search_after={'yes' if rb['search_after'] else 'null'}")
                    if "error" in rb or "err" in rb:
                        parts.append(f"resp_err={rb}")
                    resp_info = ", ".join(parts)
            except Exception:
                pass

        lines.append(
            f"  [{i:02d}] {e['startedDateTime']} | {req['method']:4s} {res['status']:3d}{err} | "
            f"{e['time']:7.1f}ms (wait={t.get('wait',0):6.1f}ms, blk={t.get('blocked',0):6.1f}ms) | {path_q}"
        )
        if req_info or resp_info:
            lines.append(f"       {req_info} | {resp_info} | size={res['content'].get('size',0):,}B")

    return summary, lines


def analyze_trace(trace_path: str):
    with open(trace_path, "r", encoding="utf-8") as f:
        trace = json.load(f)

    meta = trace.get("metadata", {})
    events = trace.get("traceEvents", [])
    win = meta.get("modifications", {}).get("initialBreadcrumb", {}).get("window", {})
    base_ts = win.get("min", 0)
    dur_s = win.get("range", 0) / 1e6 if win else 0.0

    main_tids = {
        e["pid"]: e["tid"]
        for e in events
        if e.get("ph") == "M" and e.get("name") == "thread_name" and e.get("args", {}).get("name") == "CrRendererMain"
    }

    main_lt = [
        e for e in events
        if e.get("name") == "RunTask" and e.get("dur", 0) > 50000 and main_tids.get(e.get("pid")) == e.get("tid")
    ]
    durs = [e["dur"] / 1000.0 for e in main_lt]

    cats = [
        "FunctionCall", "FireAnimationFrame", "MinorGC", "MajorGC",
        "EvaluateScript", "UpdateLayoutTree", "Layout", "Paint", "TimerFire"
    ]
    by_cat = {}
    for e in events:
        if main_tids.get(e.get("pid")) == e.get("tid") and e.get("name") in cats and e.get("dur", 0) > 0:
            by_cat.setdefault(e["name"], []).append(e["dur"] / 1000.0)

    console_errs = Counter(
        e.get("args", {}).get("message", {}).get("content", "unknown")
        for e in events if e.get("name") == "ConsoleMessage::Error"
    )

    summary = {
        "file": os.path.basename(trace_path),
        "path": trace_path,
        "dur_s": dur_s,
        "lt_count": len(durs),
        "lt_max_ms": max(durs, default=0.0),
        "lt_sum_ms": sum(durs),
        "console_errs": sum(console_errs.values()),
    }

    lines = []
    lines.append("=" * 80)
    lines.append(f"TRACE FILE : {trace_path}")
    lines.append(
        f"Size       : {os.path.getsize(trace_path):,} bytes | StartTime: {meta.get('startTime')} | "
        f"Duration: {dur_s:.2f}s | Events: {len(events):,}"
    )
    lines.append("-" * 80)
    lines.append(
        f"Long tasks (>50ms, CrRendererMain): count={len(durs)}, "
        f"max={max(durs, default=0):.1f}ms, sum={sum(durs):.1f}ms"
    )

    lines.append("\nTOP 10 LONGEST MAIN-THREAD TASKS:")
    for idx, e in enumerate(sorted(main_lt, key=lambda x: -x["dur"])[:10], 1):
        lines.append(f"  #{idx:02d}  t={(e['ts'] - base_ts)/1e6:6.2f}s  dur={e['dur']/1000.0:7.1f}ms")

    lines.append("\nMAIN-THREAD CATEGORY TOTALS:")
    for name, vals in sorted(by_cat.items(), key=lambda x: -sum(x[1])):
        lines.append(f"  {name:<20} count={len(vals):5d}  total={sum(vals):8.1f}ms  max={max(vals):7.1f}ms")

    lines.append(f"\nCONSOLE ERRORS ({sum(console_errs.values())} total):")
    if console_errs:
        for msg, cnt in console_errs.most_common():
            lines.append(f"  {cnt:3d}x  {msg}")
    else:
        lines.append("  (none)")

    return summary, lines


def usage():
    print(f"""Usage: {sys.argv[0]} [DIR]

Read-only: turns every *.har and Trace-*.json file directly inside DIR into one sanitized
text report, written back to DIR/claude_perf_report.txt. Writes nothing else; reads nothing
outside DIR.

  DIR   Directory holding the capture files (not recursive). Defaults to a past run's path
        hardcoded in this script - always pass your own directory.

See docs/ANALYZE-PERF-RUN-HOWTO.md for what each report section means.""")


def main():
    if len(sys.argv) > 1 and sys.argv[1] in ("-h", "--help"):
        usage()
        sys.exit(0)
    base_dir = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_DIR)
    out_path = os.path.join(base_dir, "claude_perf_report.txt")

    har_files = sorted(glob.glob(os.path.join(base_dir, "*.har")))
    trace_files = sorted(glob.glob(os.path.join(base_dir, "Trace-*.json")))

    if not har_files and not trace_files:
        print(f"No .har or Trace-*.json files found in {base_dir}")
        sys.exit(1)

    har_summaries, har_sections = [], []
    for hp in har_files:
        s, sec = analyze_har(hp)
        har_summaries.append(s)
        har_sections.append(sec)

    trace_summaries, trace_sections = [], []
    for tp in trace_files:
        s, sec = analyze_trace(tp)
        trace_summaries.append(s)
        trace_sections.append(sec)

    report = []
    report.append("=== SANITIZED CHROME DEVTOOLS PERFORMANCE & NETWORK REPORT ===")
    report.append(f"Source directory: {base_dir}")
    report.append(f"HAR files ({len(har_files)}):")
    for hp in har_files:
        report.append(f"  - {hp}")
    report.append(f"Trace files ({len(trace_files)}):")
    for tp in trace_files:
        report.append(f"  - {tp}")
    report.append("(Sanitized: no auth headers, cookies, tokens, IPs, cf-ray, report-to, or raw payloads)\n")

    if har_summaries:
        report.append("--- QUICK COMPARISON: HAR FILES ---")
        report.append(f"  {'File':<20} {'API':>5} {'Peak':>6} {'WR_Dups':>8} {'Batch_200':>10} {'Batch_500':>10} {'Batch_0':>8} {'Max_IDs':>8}")
        for s in har_summaries:
            report.append(
                f"  {s['file']:<20} {s['api_calls']:>5} {s['peak_overall']:>6} {s['wr_dups']:>8} "
                f"{s['batch_200']:>10} {s['batch_500']:>10} {s['batch_err0']:>8} {s['max_run_ids']:>8}"
            )
        report.append("")

    if trace_summaries:
        report.append("--- QUICK COMPARISON: PERFORMANCE TRACES ---")
        report.append(f"  {'File':<28} {'Dur(s)':>7} {'LT>50ms':>8} {'Max(ms)':>9} {'Sum(ms)':>10} {'Errs':>5}")
        for s in trace_summaries:
            report.append(
                f"  {s['file']:<28} {s['dur_s']:>7.2f} {s['lt_count']:>8} "
                f"{s['lt_max_ms']:>9.1f} {s['lt_sum_ms']:>10.1f} {s['console_errs']:>5}"
            )
        report.append("")

    for sec in har_sections:
        report.extend(sec)
        report.append("")

    for sec in trace_sections:
        report.extend(sec)
        report.append("")

    with open(out_path, "w", encoding="utf-8") as f:
        f.write("\n".join(report) + "\n")

    print(f"Wrote sanitized report: {out_path} ({len(report)} lines)")


if __name__ == "__main__":
    main()
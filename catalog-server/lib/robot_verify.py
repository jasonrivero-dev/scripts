"""Compares robot software reports on S3 with the catalog database; called by robot-verify.sh."""

import json
import subprocess
import sys
import tomllib
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

RESULTS = ("match", "different", "changed", "missing", "gone", "failed")
NO_REPORT = "no report"


def targets(config, only):
    tables = tomllib.loads(Path(config).read_text()).get("robot_data", {})
    keys = [k for k in only.split(",") if k] or list(tables)
    unknown = [k for k in keys if k not in tables]
    if unknown or not keys:
        sys.exit(f"unknown robot bucket key: {', '.join(unknown) or '-'} (choose from {', '.join(tables) or 'none'})")
    for key in keys:
        print(key, tables[key]["bucket"], tables[key]["aws_profile"], sep="\t")


def aws(profile, *args):
    done = subprocess.run(["aws", "s3api", *args, "--profile", profile, "--output", "json"], capture_output=True, text=True)
    return done.returncode, done.stdout, " ".join(done.stderr.split())


def robots_of(bucket, profile):
    code, out, err = aws(profile, "list-objects-v2", "--bucket", bucket, "--delimiter", "/", "--query", "CommonPrefixes[].Prefix")
    if code:
        raise RuntimeError(err)
    return [prefix.rstrip("/") for prefix in json.loads(out or "null") or []]


def fetch(bucket, profile, robot, report_object, path):
    code, out, err = aws(profile, "get-object", "--bucket", bucket, "--key", f"{robot}/{report_object}", str(path))
    if code:
        return {"error": NO_REPORT if "NoSuchKey" in err else err}
    head = json.loads(out)
    data = path.read_bytes()
    path.unlink()
    return {"etag": head["ETag"].strip('"'), "date": head["LastModified"], "data": data}


def refuse_constant(name):
    raise ValueError(f"{name} is not JSON")


def text_problem(item, field, limit):
    value = item.get(field)
    if not isinstance(value, str) or not value.strip():
        return f"no {field}"
    if "\0" in value or len(value.encode("utf-8", "surrogatepass")) > limit:
        return f"unusable {field}"
    return None


def entry_problem(item, limit):
    if not isinstance(item, dict):
        return "not an object"
    problem = text_problem(item, "name", limit) or text_problem(item, "version", limit)
    if problem:
        return problem
    bad = [f for f in ("publisher", "install_date") if isinstance(item.get(f), str) and "\0" in item[f]]
    return f"unusable {bad[0]}" if bad else None


def parse(data, max_bytes, limit):
    """The rules of parse_robot_report in catalog-server; returns None for a file that cannot be read at all."""
    if len(data) > max_bytes:
        return None
    try:
        items = json.loads(data.decode("utf-8"), parse_constant=refuse_constant)
    except (ValueError, RecursionError):
        return None
    if not isinstance(items, list):
        return None
    entries, skipped = {}, []
    for item in items:
        problem = entry_problem(item, limit)
        if problem:
            skipped.append((problem, item))
            continue
        publisher, date = item.get("publisher"), item.get("install_date")
        usable_date = isinstance(date, (str, int, float)) and not isinstance(date, bool)
        entries.setdefault((item["name"], item["version"]),
                           (publisher if isinstance(publisher, str) else None, date if usable_date else None))
    return entries, skipped


def differences(file_entries, stored_entries):
    lines = [f"only on S3: {n} {v}" for n, v in sorted(file_entries.keys() - stored_entries.keys())]
    lines += [f"only in the catalog: {n} {v}" for n, v in sorted(stored_entries.keys() - file_entries.keys())]
    for key in sorted(file_entries.keys() & stored_entries.keys()):
        if file_entries[key] != stored_entries[key]:
            lines.append(f"{key[0]} {key[1]}: publisher and date on S3 {file_entries[key]}, in the catalog {stored_entries[key]}")
    return lines


def judge(got, stored, max_bytes, limit):
    """Returns the result, its detail lines, and the parsed file (None when unreadable or absent)."""
    if got.get("error") == NO_REPORT:
        return ("gone", ["no report on S3 now"], None) if stored else (NO_REPORT, [], None)
    if "error" in got:
        return "failed", [got["error"]], None
    parsed = parse(got["data"], max_bytes, limit)
    if stored is None:
        return "missing", [f"report of {got['date']}"], parsed
    if parsed is None:
        lines = [] if stored["outcome"] == "malformed" else ["the file cannot be read, and the catalog says it can"]
    elif stored["outcome"] == "malformed":
        lines = ["the file can be read, and the catalog says it cannot"]
    else:
        lines = differences(parsed[0], {(n, v): (p, d) for n, v, p, d in stored["entries"]})
    if not lines:
        return "match", [], parsed
    return ("different" if got["etag"] == stored["etag"] else "changed"), lines, parsed


def clean(text):
    return "".join(c if c.isprintable() else "?" for c in str(text))


def table(rows):
    widths = [max(len(str(row[i])) for row in rows) for i in range(len(rows[0]))]
    for row in rows:
        print("  " + "  ".join(str(c).ljust(w) for c, w in zip(row, widths)).rstrip())


def section(title, lines):
    print(f"\n== {title}")
    for line in lines or ["none"]:
        print("  " + clean(line))


def compare(targets_file, database, work, report_object, max_bytes, limit, prefix, manager, workers):
    max_bytes, limit = int(max_bytes), int(limit)
    stored = defaultdict(dict)
    for line in Path(database).read_text().split("\n")[:-1]:
        row = json.loads(line)
        stored[row["bucket"]][row["robot"]] = row
    counts, rows, details, empty, unreadable, skipped, bundles, problems = Counter(), [], [], [], [], [], [], []
    entries_compared = 0
    header = ["bucket", "listed", "no report", "reports", *RESULTS, "empty", "unreadable", "newest report"]
    for line in Path(targets_file).read_text().splitlines():
        key, bucket, profile = line.split("\t")
        try:
            listed = robots_of(bucket, profile)
        except RuntimeError as err:
            problems.append(f"{key}: the bucket cannot be listed: {err}")
            continue
        names = sorted(set(listed) | set(stored[bucket]))
        with ThreadPoolExecutor(int(workers)) as pool:
            files = list(pool.map(lambda job: fetch(bucket, profile, job[1], report_object, Path(work, f"report-{job[0]}")), enumerate(names)))
        tally, dates, empties, unread = Counter(), [], 0, 0
        for robot, got in zip(names, files):
            name = f"{key}:{robot}"
            result, lines, parsed = judge(got, stored[bucket].get(robot), max_bytes, limit)
            tally[result] += 1
            details += [f"{result}  {name}  {text}" for text in lines]
            if "data" not in got:
                continue
            day = datetime.fromisoformat(got["date"]).date().isoformat()
            dates.append(day)
            if parsed is None:
                unread += 1
                unreadable.append(f"{name}  {len(got['data'])} bytes, report of {day}")
                continue
            entries_compared += len(parsed[0])
            if not parsed[0]:
                empties += 1
                empty.append(f"{name}  report of {day}, {'[] (empty list)' if not parsed[1] else f'{len(parsed[1])} unusable program(s)'}")
            skipped += [f"{name}  {why}: {json.dumps(item)[:160]}" for why, item in parsed[1]]
            found = [f"{n} {v}" for n, v in sorted(parsed[0]) if n.startswith(prefix) and n != manager]
            if found:
                bundles.append(f"{name}  {', '.join(found)}")
        counts += tally
        rows.append([key, len(listed), tally[NO_REPORT], len(dates), *(tally[r] for r in RESULTS), empties, unread, max(dates, default="-")])
    print(f"\n== 1. Robots per bucket ({datetime.now():%Y-%m-%d %H:%M})")
    table([header, *rows])
    section("2. Robots that do not match", problems + details)
    section("3. Robots whose report on S3 has no usable program", empty)
    section("4. Reports on S3 that cannot be read", unreadable)
    section(f"5. Programs in the files that the catalog leaves out ({len(skipped)})", skipped)
    section(f"6. Robots whose report on S3 names a bundle ({len(bundles)})", bundles)
    wrong = sum(counts[r] for r in RESULTS if r != "match")
    ok = not wrong and not problems and counts["match"]
    print(f"\n== Result: {'PASS' if ok else 'FAIL'}: {counts['match']} robots match, {wrong} do not, "
          f"{len(problems)} bucket(s) not read, {entries_compared} programs read from S3")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.stdout.reconfigure(errors="backslashreplace")
    if sys.argv[1] == "targets":
        targets(*sys.argv[2:])
    else:
        sys.exit(compare(*sys.argv[2:]))

#!/usr/bin/env python3
"""Read-only inventory of one robot data bucket: robot prefixes, the objects under <robot>/<health folder>/,
counts per name pattern, sizes, oldest and newest LastModified, and one saved sample per distinct format.
Calls only s3api list-objects-v2 and get-object through the aws CLI; writes only under --out-dir and --get-dir."""
import argparse
import concurrent.futures
import fnmatch
import gzip
import io
import json
import os
import re
import subprocess
import sys

FIRST_LINES = 1
PAGE_SIZE = 1000
GZIP_LIMIT = 20 * 1024 * 1024
SHAPE_DEPTH = 2
SHAPE_KEYS_SHOWN = 40
TEXT_SIG_CHARS = 60
HEADER_CHARS = 120
OTHER_NAMES_SHOWN = 15
SAMPLE_REPORT_LIMIT = 60


def aws(profile, *args):
    p = subprocess.run(["aws", "s3api", *args, "--profile", profile, "--output", "json"], capture_output=True, text=True)
    return p.returncode, p.stdout, "\n".join(p.stderr.strip().splitlines()[:FIRST_LINES])


def list_page(profile, bucket, prefix, delimiter, token):
    args = ["list-objects-v2", "--no-paginate", "--bucket", bucket, "--prefix", prefix, "--max-keys", str(PAGE_SIZE)]
    if delimiter:
        args += ["--delimiter", "/"]
    if token:
        args += ["--continuation-token", token]
    rc, out, err = aws(profile, *args)
    if rc != 0:
        return None, err or "aws failed"
    data = json.loads(out or "{}")
    return data, None


def list_robots(profile, bucket, limit):
    """Top-level prefixes. Returns (prefixes, truncated, error)."""
    prefixes, token = [], None
    while True:
        data, err = list_page(profile, bucket, "", True, token)
        if err:
            return prefixes, False, err
        prefixes += [p["Prefix"] for p in data.get("CommonPrefixes") or []]
        token = data.get("NextContinuationToken") if data.get("IsTruncated") else None
        if len(prefixes) >= limit:
            return prefixes[:limit], bool(token) or len(prefixes) > limit, None
        if not token:
            return prefixes, False, None


def list_keys(profile, bucket, prefix, limit):
    """Every key under a prefix. Returns (objects, truncated, error)."""
    objs, token = [], None
    while True:
        data, err = list_page(profile, bucket, prefix, False, token)
        if err:
            return objs, False, err
        objs += data.get("Contents") or []
        token = data.get("NextContinuationToken") if data.get("IsTruncated") else None
        if len(objs) >= limit:
            return objs[:limit], bool(token) or len(objs) > limit, None
        if not token:
            return objs, False, None


def classify(name, patterns):
    low = name.lower()
    for label, glob in patterns:
        if fnmatch.fnmatchcase(low, glob.lower()):
            return label
    return "other"


def normalize(name):
    return re.sub(r"\d+", "N", name)


def robot_type(robot):
    m = re.match(r"[A-Za-z]+", robot)
    if m:
        return m.group(0)
    return "numeric" if robot[:1].isdigit() else "other"


def shape(obj, depth):
    if isinstance(obj, dict):
        keys = sorted(obj)[:SHAPE_KEYS_SHOWN]
        if depth <= 1:
            return "{" + ",".join(keys) + "}"
        return "{" + ",".join(k + (shape(obj[k], depth - 1) if isinstance(obj[k], (dict, list)) else "") for k in keys) + "}"
    if isinstance(obj, list):
        return "[]" + (shape(obj[0], depth - 1) if obj and isinstance(obj[0], (dict, list)) and depth > 1 else "")
    return ""


def fingerprint(data):
    prefix = ""
    if data[:2] == b"\x1f\x8b":
        try:
            data = gzip.GzipFile(fileobj=io.BytesIO(data)).read(GZIP_LIMIT)
            prefix = "gzip+"
        except OSError:
            return "gzip-invalid"
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return prefix + "binary"
    try:
        obj = json.loads(text)
        return prefix + "json" + shape(obj, SHAPE_DEPTH)
    except ValueError:
        pass
    line = next((ln for ln in text.splitlines() if ln.strip()), "")
    if "\t" in line:
        return prefix + "tsv:%d columns, header=%s" % (line.count("\t") + 1, line[:HEADER_CHARS])
    return prefix + "text:" + normalize(line)[:TEXT_SIG_CHARS]


def save_sample(get_dir, bucket, obj, data):
    path = os.path.join(get_dir, bucket, obj["Key"])
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)
    os.chmod(path, 0o600)
    with open(path + ".etag", "w") as f:
        f.write(obj.get("ETag", ""))
    os.chmod(path + ".etag", 0o600)
    return path


def read_object(profile, bucket, obj, get_dir, max_bytes):
    """Returns (data, state): the bytes of one object, from the saved copy when its ETag matches."""
    key = obj["Key"]
    if key.startswith("/") or ".." in key.split("/") or any(ord(c) < 32 for c in key):
        return None, "skipped: unsafe key"
    if obj["Size"] > max_bytes:
        return None, "skipped: %d bytes over the limit %d" % (obj["Size"], max_bytes)
    path = os.path.join(get_dir, bucket, key)
    etag = obj.get("ETag", "")
    if os.path.isfile(path) and os.path.isfile(path + ".etag") and open(path + ".etag").read() == etag:
        with open(path, "rb") as f:
            return f.read(), "cached"
    tmp = os.path.join(os.path.dirname(get_dir), "inventory", ".get.%d.%d" % (os.getpid(), abs(hash(key))))
    os.makedirs(os.path.dirname(tmp), mode=0o700, exist_ok=True)
    rc, _out, err = aws(profile, "get-object", "--bucket", bucket, "--key", key, tmp)
    if rc != 0:
        return None, "error: " + err
    try:
        with open(tmp, "rb") as f:
            return f.read(), "fetched"
    finally:
        os.unlink(tmp)


def build_stats(objects, patterns, words):
    stats, names, packagelike = {}, {}, {}
    for robot, obj in objects:
        rel = obj["Key"].split("/", 2)[2] if obj["Key"].count("/") >= 2 else obj["Key"]
        name = rel.rsplit("/", 1)[-1]
        label = classify(name, patterns)
        s = stats.setdefault(label, {"count": 0, "robots": set(), "bytes": 0, "min": None, "max": None, "oldest": None, "newest": None})
        s["count"] += 1
        s["robots"].add(robot)
        s["bytes"] += obj["Size"]
        s["min"] = obj["Size"] if s["min"] is None else min(s["min"], obj["Size"])
        s["max"] = obj["Size"] if s["max"] is None else max(s["max"], obj["Size"])
        lm = obj["LastModified"]
        s["oldest"] = lm if s["oldest"] is None or lm < s["oldest"] else s["oldest"]
        s["newest"] = lm if s["newest"] is None or lm > s["newest"] else s["newest"]
        if label == "other":
            n = names.setdefault(normalize(name), {"count": 0, "example": name})
            n["count"] += 1
        if any(w in name.lower() for w in words):
            p = packagelike.setdefault(normalize(name), {"count": 0, "example": name, "label": label})
            p["count"] += 1
    return stats, names, packagelike


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--profile", required=True)
    ap.add_argument("--bucket", required=True)
    ap.add_argument("--health-folder", required=True)
    ap.add_argument("--pattern", action="append", default=[], help="label=glob, matched in order on the object name")
    ap.add_argument("--package-words", required=True)
    ap.add_argument("--fetch-labels", required=True)
    ap.add_argument("--fetch-cap", type=int, required=True)
    ap.add_argument("--fetch-max-bytes", type=int, required=True)
    ap.add_argument("--max-robots", type=int, required=True)
    ap.add_argument("--max-keys-per-robot", type=int, required=True)
    ap.add_argument("--workers", type=int, required=True)
    ap.add_argument("--no-fetch", action="store_true")
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--get-dir", required=True)
    a = ap.parse_args()
    os.umask(0o077)
    patterns = [tuple(p.split("=", 1)) for p in a.pattern]
    words = [w.strip().lower() for w in a.package_words.split(",") if w.strip()]
    fetch_labels = {w.strip() for w in a.fetch_labels.split(",") if w.strip()}
    os.makedirs(a.out_dir, mode=0o700, exist_ok=True)
    lines = []

    def say(text=""):
        print(text)
        lines.append(text)

    say("== inventory profile=%s bucket=%s" % (a.profile, a.bucket))
    robots, trunc_robots, err = list_robots(a.profile, a.bucket, a.max_robots)
    summary = os.path.join(a.out_dir, "summary.tsv")
    if err:
        say("UNREADABLE: %s" % err)
        with open(summary, "w") as f:
            f.write("%s\t%s\tUNREADABLE\t0\t0\t0\t0\t0\t%s\n" % (a.profile, a.bucket, err.replace("\t", " ")))
        write_report(a.out_dir, lines)
        return 1
    say("robot prefixes: %d%s" % (len(robots), " (TRUNCATED at --max-robots %d; more exist)" % a.max_robots if trunc_robots else ""))
    objects, trunc_keys, failed = [], [], []

    def one(prefix):
        objs, trunc, e = list_keys(a.profile, a.bucket, prefix + a.health_folder + "/", a.max_keys_per_robot)
        return prefix.rstrip("/"), objs, trunc, e

    with concurrent.futures.ThreadPoolExecutor(max_workers=a.workers) as pool:
        for robot, objs, trunc, e in pool.map(one, robots):
            objects += [(robot, o) for o in objs]
            if trunc:
                trunc_keys.append(robot)
            if e:
                failed.append((robot, e))
    objects.sort(key=lambda t: t[1]["Key"])
    with_health = len({r for r, _ in objects})
    say("robots with objects under %s/: %d   without: %d" % (a.health_folder, with_health, len(robots) - with_health - len(failed)))
    say("objects under %s/: %d   bytes: %d" % (a.health_folder, len(objects), sum(o["Size"] for _, o in objects)))
    if objects:
        say("oldest: %s   newest: %s" % (min(o["LastModified"] for _, o in objects), max(o["LastModified"] for _, o in objects)))
    for robot, e in failed[:SAMPLE_REPORT_LIMIT]:
        say("UNREADABLE robot %s: %s" % (robot, e))
    if len(failed) > SAMPLE_REPORT_LIMIT:
        say("... %d more unreadable robot prefixes" % (len(failed) - SAMPLE_REPORT_LIMIT))
    if trunc_keys:
        say("TRUNCATED: %d robot(s) have more than %d keys under %s/ (first: %s)" % (len(trunc_keys), a.max_keys_per_robot, a.health_folder, trunc_keys[0]))
    names_tsv = os.path.join(a.out_dir, "objects.tsv")
    with open(names_tsv, "w") as f:
        for robot, o in objects:
            f.write("%s\t%s\t%d\t%s\t%s\n" % (robot, o["Key"], o["Size"], o["LastModified"], o.get("ETag", "")))
    say("listing saved: %s" % names_tsv)

    stats, other_names, packagelike = build_stats(objects, patterns, words)
    say("")
    say("%-24s %7s %7s %12s %10s %10s  %-25s %s" % ("PATTERN", "COUNT", "ROBOTS", "BYTES", "MIN", "MAX", "OLDEST", "NEWEST"))
    for label in [l for l, _ in patterns] + ["other"]:
        s = stats.get(label)
        if not s:
            say("%-24s %7d %7d %12d %10s %10s  %-25s %s" % (label, 0, 0, 0, "-", "-", "-", "-"))
            continue
        say("%-24s %7d %7d %12d %10d %10d  %-25s %s" % (label, s["count"], len(s["robots"]), s["bytes"], s["min"], s["max"], s["oldest"], s["newest"]))
    if other_names:
        say("")
        say("names in 'other' (digits shown as N), most frequent first:")
        for norm, n in sorted(other_names.items(), key=lambda kv: -kv[1]["count"])[:OTHER_NAMES_SHOWN]:
            say("  %6d  %s   (e.g. %s)" % (n["count"], norm, n["example"]))
        if len(other_names) > OTHER_NAMES_SHOWN:
            say("  ... %d more distinct names in %s" % (len(other_names) - OTHER_NAMES_SHOWN, names_tsv))
    say("")
    say("names that look like a package report (words: %s):" % ",".join(words))
    if packagelike:
        for norm, n in sorted(packagelike.items(), key=lambda kv: -kv[1]["count"]):
            say("  %6d  %s   pattern=%s (e.g. %s)" % (n["count"], norm, n["label"], n["example"]))
    else:
        say("  none")

    samples = []
    if not a.no_fetch:
        candidates = []
        for robot, o in objects:
            name = o["Key"].rsplit("/", 1)[-1]
            label = classify(name, patterns)
            if label in fetch_labels or any(w in name.lower() for w in words):
                candidates.append((robot, label if label != "other" else "package-like", o))
        skipped_cap = max(0, len(candidates) - a.fetch_cap)
        candidates = candidates[:a.fetch_cap]
        say("")
        say("reading %d object(s) to fingerprint their format%s" % (len(candidates), " (%d more not read: --fetch-cap %d)" % (skipped_cap, a.fetch_cap) if skipped_cap else ""))
        fp_path = os.path.join(a.out_dir, "fingerprints.tsv")
        fp_cache = {}
        if os.path.isfile(fp_path):
            for ln in open(fp_path).read().splitlines():
                parts = ln.split("\t", 2)
                if len(parts) == 3:
                    fp_cache[(parts[0], parts[1])] = parts[2]

        def read(c):
            cached = fp_cache.get((c[2]["Key"], c[2].get("ETag", "")))
            if cached is not None:
                return c, None, "fingerprint cached", cached
            data, state = read_object(a.profile, a.bucket, c[2], a.get_dir, a.fetch_max_bytes)
            return c, data, state, None

        with concurrent.futures.ThreadPoolExecutor(max_workers=a.workers) as pool:
            results = list(pool.map(read, candidates))
        seen, formats, problems, fp_new = set(), {}, [], {}
        for (robot, label, o), data, state, sig in results:
            if sig is None:
                if data is None:
                    problems.append("%s: %s" % (o["Key"], state))
                    continue
                sig = fingerprint(data)
            fp_new[(o["Key"], o.get("ETag", ""))] = sig
            fm = formats.setdefault((label, sig), {"count": 0, "robots": set(), "oldest": None, "newest": None})
            fm["count"] += 1
            fm["robots"].add(robot)
            lm = o["LastModified"]
            fm["oldest"] = lm if fm["oldest"] is None or lm < fm["oldest"] else fm["oldest"]
            fm["newest"] = lm if fm["newest"] is None or lm > fm["newest"] else fm["newest"]
            key = (label, robot_type(robot), sig)
            if key not in seen:
                if data is None:
                    data, state = read_object(a.profile, a.bucket, o, a.get_dir, a.fetch_max_bytes)
                    if data is None:
                        problems.append("%s: %s" % (o["Key"], state))
                        continue
                seen.add(key)
                samples.append((label, robot_type(robot), sig, save_sample(a.get_dir, a.bucket, o, data), o))
        with open(fp_path, "w") as f:
            for (k, e), sg in sorted(fp_new.items()):
                f.write("%s\t%s\t%s\n" % (k, e, sg))
        say("distinct formats: %d" % len(formats))
        for (label, sig), fm in sorted(formats.items()):
            say("  %-14s %5d object(s) %4d robot(s) %s .. %s" % (label, fm["count"], len(fm["robots"]), fm["oldest"], fm["newest"]))
            say("      format: %s" % sig)
        for p in problems[:SAMPLE_REPORT_LIMIT]:
            say("NOT READ %s" % p)
        say("")
        say("samples saved (one per pattern, robot type and format; mode 0600):")
        samples_tsv = os.path.join(a.out_dir, "samples.tsv")
        with open(samples_tsv, "w") as f:
            for label, rtype, sig, path, o in samples:
                say("  %-14s %-8s %s" % (label, rtype, path))
                f.write("%s\t%s\t%s\t%s\t%s\n" % (label, rtype, path, o["Key"], sig))
        if not samples:
            say("  none")
    sv = stats.get("software_version", {}).get("count", 0)
    ip = stats.get("installed_packages", {}).get("count", 0)
    pl = sum(p["count"] for p in packagelike.values())
    with open(summary, "w") as f:
        f.write("%s\t%s\tok\t%d\t%d\t%d\t%d\t%d\t-\n" % (a.profile, a.bucket, len(robots), len(objects), sv, ip, pl))
    write_report(a.out_dir, lines)
    return 1 if failed else 0


def write_report(out_dir, lines):
    path = os.path.join(out_dir, "report.txt")
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(path, 0o600)
    print("report saved: %s" % path)


if __name__ == "__main__":
    sys.exit(main())

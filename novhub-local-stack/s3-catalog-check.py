#!/usr/bin/env python3
"""Read-only check of the catalog sources for one profile: the artifacts bucket (bundle.toml,
bundle-status, sbom) against the apt Packages index of the repository bucket.
Calls only s3api list-objects-v2 and get-object through the aws CLI; writes only under --out-dir."""
import argparse
import collections
import concurrent.futures
import datetime
import json
import os
import re
import subprocess
import sys
import tomllib

KEY_TOML = re.compile(r"^([^/]+)/([^/]+)/([^/]+)/bundle\.toml$")
KEY_SBOM = re.compile(r"^([^/]+)/([^/]+)/([^/]+)/[^/]*-sbom\.json$")
RC_DASH = re.compile(r"-rc-\d+")
DEP_NAME = re.compile(r"^\s*([^\s(]+)")
DEP_EXACT = re.compile(r"\(\s*=\s*([^)\s]+)\s*\)")
STATUS_FIELDS = ("status", "name", "version", "toml", "commit", "run_url", "updated_at", "error")
FIRST_LINES = 1
LAYOUT_FOLDERS_SHOWN = 30
ORPHANS_SHOWN = 10
FAILS_SHOWN = 40


def aws(profile, *args):
    p = subprocess.run(["aws", "s3api", *args, "--profile", profile, "--output", "json"],
                       capture_output=True, text=True)
    return p.returncode, p.stdout, "\n".join(p.stderr.strip().splitlines()[:FIRST_LINES])


def list_all(profile, bucket, max_keys):
    """Returns (objects, top_level_folders, truncated, error)."""
    objs, token, truncated = [], None, False
    while True:
        args = ["list-objects-v2", "--no-paginate", "--bucket", bucket, "--max-keys", "1000"]
        if token:
            args += ["--continuation-token", token]
        rc, out, err = aws(profile, *args)
        if rc != 0:
            return objs, [], truncated, err or "aws failed"
        data = json.loads(out or "{}")
        objs += data.get("Contents") or []
        token = data.get("NextContinuationToken") if data.get("IsTruncated") else None
        if token and len(objs) >= max_keys:
            truncated = True
            break
        if not token:
            break
    return objs, sorted({o["Key"].split("/")[0] + ("/" if "/" in o["Key"] else "") for o in objs}), truncated, None


def when(obj):
    return datetime.datetime.fromisoformat(obj["LastModified"]) if obj else None


def fetch(profile, bucket, obj, out_dir, max_bytes):
    """Saves one object (cached by ETag). Returns (path, state) with state cached|fetched|skipped:<why>|error:<msg>."""
    key = obj["Key"]
    if key.startswith("/") or ".." in key.split("/") or any(ord(c) < 32 for c in key):
        return None, "skipped: unsafe key"
    if obj["Size"] > max_bytes:
        return None, f"skipped: {obj['Size']} bytes over the limit {max_bytes}"
    path = os.path.join(out_dir, bucket, key)
    etag = obj.get("ETag", "")
    if os.path.isfile(path) and os.path.isfile(path + ".etag") and open(path + ".etag").read() == etag:
        return path, "cached"
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = path + ".part"
    rc, _out, err = aws(profile, "get-object", "--bucket", bucket, "--key", key, tmp)
    if rc != 0:
        return None, f"error: {err}"
    os.replace(tmp, path)
    with open(path + ".etag", "w") as f:
        f.write(etag)
    return path, "fetched"


def parse_packages(text):
    entries = []
    for stanza in text.split("\n\n"):
        d = {}
        for line in stanza.split("\n"):
            if ":" in line and not line.startswith(" "):
                k, v = line.split(":", 1)
                d[k] = v.strip()
        if d.get("Package"):
            entries.append(d)
    return entries


def parse_depends(value):
    deps = []
    for part in value.split(","):
        m = DEP_NAME.match(part)
        if m:
            e = DEP_EXACT.search(part)
            deps.append((m.group(1), e.group(1) if e else None))
    return deps


def check_toml(path, key_name, key_ver, name_prefix, deps):
    """Returns (problems, exceptions, version_diffs). deps = [(name, exact version)] or None."""
    problems, exceptions, diffs = [], [], []
    with open(path, "rb") as f:
        raw = f.read()
    if not raw.strip():
        return ["empty file"], [], []
    try:
        doc = tomllib.loads(raw.decode("utf-8"))
    except (tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
        return [f"invalid TOML: {e}"], [], []
    b = doc.get("bundle")
    if not isinstance(b, dict) or not isinstance(b.get("packages"), list):
        return ["no [bundle] table with a packages list"], [], []
    if b.get("name") != key_name or b.get("version") != key_ver:
        problems.append(f"toml says {b.get('name')} {b.get('version')} but the key says {key_name} {key_ver}")
    if deps is None:
        return problems, exceptions, diffs
    dep_map = dict(deps)
    mapped = set()
    for p in b["packages"]:
        n, v = p.get("name"), p.get("version")
        if not isinstance(n, str) or not isinstance(v, str):
            problems.append(f"package entry without name or version: {p}")
            continue
        m = name_prefix + n.replace("_", "-")
        mapped.add(m)
        if m not in dep_map:
            alt = n.replace("_", "-")
            exceptions.append(f"{n} -> {m} not in Depends" + (f" (Depends has {alt})" if alt in dep_map else ""))
        elif dep_map[m] is not None and dep_map[m] != v:
            kind = "dot/dash only" if dep_map[m].replace("-", ".") == v.replace("-", ".") else "different"
            diffs.append(f"{m}: toml {v} / Depends {dep_map[m]} ({kind})")
    for n in dep_map:
        if n not in mapped:
            exceptions.append(f"Depends {n} has no toml package")
    return problems, exceptions, diffs


def check_status(path, key_name, key_ver):
    with open(path, "rb") as f:
        raw = f.read()
    if not raw.strip():
        return ["empty file"], None
    try:
        d = json.loads(raw)
    except (json.JSONDecodeError, UnicodeDecodeError) as e:
        return [f"invalid JSON: {e}"], None
    if not isinstance(d, dict):
        return ["JSON is not an object"], None
    problems = [f"missing field {k}" for k in STATUS_FIELDS if k not in d]
    if d.get("name") != key_name or d.get("version") != key_ver:
        problems.append(f"status says {d.get('name')} {d.get('version')} but the key says {key_name} {key_ver}")
    return problems, d


def check_sbom(path):
    with open(path, "rb") as f:
        raw = f.read()
    if not raw.strip():
        return ["empty file"]
    try:
        d = json.loads(raw)
    except (json.JSONDecodeError, UnicodeDecodeError) as e:
        return [f"invalid JSON: {e}"]
    return [] if isinstance(d, dict) and "bomFormat" in d else ["no bomFormat field"]


def main():
    ap = argparse.ArgumentParser()
    for a in ("profile", "artifacts-bucket", "repo-bucket", "repo-prefixes", "index-path", "bundle-prefix",
              "name-prefix", "status-folder", "out-dir"):
        ap.add_argument("--" + a, required=True)
    for a in ("max-keys", "index-max-bytes", "sbom-max-bytes", "toml-max-bytes", "sample", "workers"):
        ap.add_argument("--" + a, required=True, type=int)
    a = ap.parse_args()
    os.umask(0o077)
    os.makedirs(a.out_dir, mode=0o700, exist_ok=True)
    lines = []

    def say(s=""):
        lines.append(s)
        print(s)

    failed = False
    say(f"== catalog-check profile={a.profile} artifacts={a.artifacts_bucket} repo={a.repo_bucket}")
    say("-- 1. Layout, readability, totals")
    listings = {}
    for label, bucket in (("artifacts", a.artifacts_bucket), ("repo", a.repo_bucket)):
        objs, folders, trunc, err = list_all(a.profile, bucket, a.max_keys)
        if err:
            failed = True
            say(f"{label} bucket {bucket}: NOT READABLE: {err}")
            listings[label] = None
            continue
        total = sum(o["Size"] for o in objs)
        say(f"{label} bucket {bucket}: readable; {len(objs)} objects, {total} bytes" + ("  TRUNCATED at --max-keys: counts are lower bounds" if trunc else "  complete"))
        per = collections.defaultdict(lambda: [0, 0])
        for o in objs:
            f0 = o["Key"].split("/")[0] + ("/" if "/" in o["Key"] else "")
            per[f0][0] += 1
            per[f0][1] += o["Size"]
        for f0 in sorted(per)[:LAYOUT_FOLDERS_SHOWN]:
            say(f"   {f0}\t{per[f0][0]} objects\t{per[f0][1]} bytes")
        if len(per) > LAYOUT_FOLDERS_SHOWN:
            say(f"   ... {len(per) - LAYOUT_FOLDERS_SHOWN} more top-level folders not shown")
        listings[label] = objs
    art, repo = listings.get("artifacts"), listings.get("repo")
    if art is None or repo is None:
        say("-- stopped: a bucket is not readable")
        save(a, lines)
        return 1

    repo_by_key = {o["Key"]: o for o in repo}
    entries = {}
    say("-- 2. Index entries")
    for prefix in [p for p in a.repo_prefixes.split(",") if p]:
        key = f"{prefix}/{a.index_path}"
        obj = repo_by_key.get(key)
        if not obj:
            say(f"index s3://{a.repo_bucket}/{key}: NOT FOUND in the listing")
            continue
        path, state = fetch(a.profile, a.repo_bucket, obj, a.out_dir, a.index_max_bytes)
        if not path:
            failed = True
            say(f"index {key}: {state}")
            continue
        found = [e for e in parse_packages(open(path, encoding="utf-8", errors="replace").read()) if e["Package"].startswith(a.bundle_prefix)]
        say(f"index {key}: {state}; {obj['Size']} bytes; ETag {obj.get('ETag')}; last-modified {obj['LastModified']}; {len(found)} {a.bundle_prefix}* entries")
        for e in found:
            deb = repo_by_key.get(f"{prefix}/{e.get('Filename', '')}") or repo_by_key.get(e.get("Filename", ""))
            ent = entries.setdefault((e["Package"], e["Version"]), {"prefixes": [], "deb": deb, "deps": parse_depends(e.get("Depends", "")), "index": obj})
            ent["prefixes"].append(prefix)
            ent["deb"] = ent["deb"] or deb

    arts = collections.defaultdict(dict)
    unmatched_keys = 0
    for o in art:
        k = o["Key"]
        m = KEY_TOML.match(k)
        if m:
            arts[(m.group(1), m.group(2))]["toml"] = o
            continue
        m = KEY_SBOM.match(k)
        if m:
            arts[(m.group(1), m.group(2))]["sbom"] = o
            continue
        if k.startswith(a.status_folder + "/") and k.endswith(".json"):
            stem = k[len(a.status_folder) + 1:-5]
            if "_" in stem:
                n, v = stem.rsplit("_", 1)
                arts[(n, v)]["status"] = o
                continue
        unmatched_keys += 1
    say(f"artifact keys not matching toml, sbom or status patterns: {unmatched_keys}")

    say("-- 3. Coverage: index entries against bundle.toml, bundle-status, sbom")
    cov = collections.Counter()
    for k, e in entries.items():
        for t in ("toml", "status", "sbom"):
            cov[t] += t in arts.get(k, {})
    say(f"index entries: {len(entries)}; with toml {cov['toml']}, with status {cov['status']}, with sbom {cov['sbom']}; deb object found for {sum(1 for e in entries.values() if e['deb'])}")
    say("without toml: " + (", ".join(f"{n} {v}" for (n, v) in sorted(entries) if "toml" not in arts.get((n, v), {})) or "none"))
    orphans = sorted(k for k in arts if k not in entries)
    say(f"artifact versions with no index entry: {len(orphans)}" + ("; first: " + ", ".join(f"{n} {v}" for n, v in orphans[:ORPHANS_SHOWN]) if orphans else ""))

    say("-- 4. Arrival: artifact LastModified minus .deb LastModified (negative = artifact first)")
    for t in ("toml", "status", "sbom"):
        before = after = unknown = 0
        for k, e in entries.items():
            o = arts.get(k, {}).get(t)
            if not o:
                continue
            if not e["deb"]:
                unknown += 1
            elif when(o) < when(e["deb"]):
                before += 1
            else:
                after += 1
        say(f"{t}: artifact before deb {before}, after deb {after}, deb not found {unknown}")
    cand = sorted(k for k, e in entries.items() if e["deb"] and "toml" in arts.get(k, {}))
    step = max(1, len(cand) // max(1, a.sample))
    for k in cand[::step][:a.sample]:
        e, g = entries[k], arts[k]
        say(f"sample {k[0]} {k[1]}: deb {e['deb']['LastModified']}; " + "; ".join(f"{t} {g[t]['LastModified']}" for t in ("toml", "status", "sbom") if t in g))

    say("-- 5. Parse and mapping checks")
    jobs = []
    for k, g in sorted(arts.items()):
        for t, o in g.items():
            jobs.append((k, t, o))
    results = []
    limit = {"toml": a.toml_max_bytes, "status": a.toml_max_bytes, "sbom": a.sbom_max_bytes}
    with concurrent.futures.ThreadPoolExecutor(max_workers=a.workers) as pool:
        futs = [(j, pool.submit(fetch, a.profile, a.artifacts_bucket, j[2], a.out_dir, limit[j[1]])) for j in jobs]
        for j, f in futs:
            results.append((j, *f.result()))
    states = collections.Counter(r[2].split(":")[0] for r in results)
    say(f"objects read: {dict(states)}")
    fails, excs, diffs, statuses, rc_dash = [], [], [], collections.Counter(), set()
    for (k, t, o), path, state in results:
        if not path:
            fails.append(f"{o['Key']}: {state}")
            continue
        if t == "toml":
            deps = entries[k]["deps"] if k in entries else None
            probs, ex, df = check_toml(path, k[0], k[1], a.name_prefix, deps)
            fails += [f"{o['Key']}: {p}" for p in probs]
            excs += [f"{k[0]} {k[1]}: {x}" for x in ex]
            diffs += [f"{k[0]} {k[1]}: {x}" for x in df]
            if deps is None:
                excs.append(f"{k[0]} {k[1]}: no index entry, names not compared")
        elif t == "status":
            probs, d = check_status(path, k[0], k[1])
            fails += [f"{o['Key']}: {p}" for p in probs]
            if d:
                statuses[str(d.get("status"))] += 1
        else:
            fails += [f"{o['Key']}: {p}" for p in check_sbom(path)]
    say(f"objects that fail to parse or fail a basic check: {len(fails)}")
    for f in fails[:FAILS_SHOWN]:
        say("   " + f)
    say(f"bundle-status values: {dict(statuses)}")
    say(f"name mapping exceptions (rule: add {a.name_prefix}, replace _ with -): {len(excs)}")
    for x in excs[:FAILS_SHOWN]:
        say("   " + x)
    say(f"toml version differs from Depends version: {len(diffs)}")
    for x in diffs[:FAILS_SHOWN]:
        say("   " + x)

    say("-- 6. Version form -rc-N")
    for k in sorted(set(entries) | set(arts)):
        if RC_DASH.search(k[1]):
            where = [w for w, ok in (("index", k in entries), ("toml", "toml" in arts.get(k, {})), ("status", "status" in arts.get(k, {})), ("sbom", "sbom" in arts.get(k, {}))) if ok]
            say(f"   {k[0]} {k[1]}: in {', '.join(where)}")
    save(a, lines)
    return 1 if failed else 0


def save(a, lines):
    path = os.path.join(a.out_dir, "report.txt")
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(path, 0o600)
    print(f"report saved: {path}")


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Safe archive extraction and grep/time-window filtering for eb-full-logs.sh.

extract: detects tar.gz/tar.bz2/zip by magic bytes, extracts into dest_dir -
  every member path is validated to stay inside dest_dir (no absolute paths,
  no '..' escapes), symlinks/hardlinks/device/fifo members are skipped, and
  nothing extracted is ever executed or chmod +x'd.
filter: walks an already-extracted directory, keeps lines matching all given
  substrings (OR'd) and, if a time window is given, whose leading timestamp
  (if the line has one) falls inside it - a line with no recognizable
  timestamp is kept regardless, since many bundle files don't prefix one.
"""
import argparse
import gzip
import os
import re
import sys
import tarfile
import zipfile
from datetime import datetime, timezone

MAX_MEMBER_BYTES = 200 * 1024 * 1024


def _is_within(base, target):
    base = os.path.realpath(base)
    target = os.path.realpath(target)
    return target == base or target.startswith(base + os.sep)


def _safe_target(dest_dir, member_name):
    if member_name.startswith("/") or member_name.startswith("\\"):
        return None
    norm = os.path.normpath(os.path.join(dest_dir, member_name))
    if not _is_within(dest_dir, norm):
        return None
    return norm


def _write(target, data):
    os.makedirs(os.path.dirname(target), mode=0o700, exist_ok=True)
    fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as out:
        out.write(data)


def extract_tar(archive_path, dest_dir):
    os.makedirs(dest_dir, mode=0o700, exist_ok=True)
    extracted = 0
    with tarfile.open(archive_path, mode="r:*") as tf:
        for member in tf.getmembers():
            if member.issym() or member.islnk():
                print(f"skip (link): {member.name}", file=sys.stderr)
                continue
            if not (member.isfile() or member.isdir()):
                print(f"skip (special file): {member.name}", file=sys.stderr)
                continue
            target = _safe_target(dest_dir, member.name)
            if target is None:
                print(f"skip (unsafe path): {member.name}", file=sys.stderr)
                continue
            if member.isdir():
                os.makedirs(target, mode=0o700, exist_ok=True)
                continue
            if member.size > MAX_MEMBER_BYTES:
                print(f"skip (too large: {member.size} bytes): {member.name}", file=sys.stderr)
                continue
            src = tf.extractfile(member)
            if src is None:
                continue
            _write(target, src.read())
            extracted += 1
    return extracted


def extract_zip(archive_path, dest_dir):
    os.makedirs(dest_dir, mode=0o700, exist_ok=True)
    extracted = 0
    with zipfile.ZipFile(archive_path) as zf:
        for info in zf.infolist():
            name = info.filename
            is_dir = name.endswith("/")
            target = _safe_target(dest_dir, name)
            if target is None:
                print(f"skip (unsafe path): {name}", file=sys.stderr)
                continue
            if is_dir:
                os.makedirs(target, mode=0o700, exist_ok=True)
                continue
            if info.file_size > MAX_MEMBER_BYTES:
                print(f"skip (too large: {info.file_size} bytes): {name}", file=sys.stderr)
                continue
            _write(target, zf.read(info))
            extracted += 1
    return extracted


def detect_and_extract(archive_path, dest_dir):
    with open(archive_path, "rb") as f:
        magic = f.read(4)
    if magic[:2] == b"\x1f\x8b":
        return "tar.gz", extract_tar(archive_path, dest_dir)
    if magic[:3] == b"BZh":
        return "tar.bz2", extract_tar(archive_path, dest_dir)
    if magic[:4] == b"PK\x03\x04":
        return "zip", extract_zip(archive_path, dest_dir)
    raise SystemExit(f"unrecognized archive format (magic={magic!r}): {archive_path}")


ISO_TS_RE = re.compile(r"(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2})")
# nginx combined log format: [16/Dec/2026:20:29:14 +0000]
NGINX_TS_RE = re.compile(r"\[(\d{2})/([A-Za-z]{3})/(\d{4}):(\d{2}:\d{2}:\d{2})")
# syslog/journald prefix: "Dec 16 20:29:14 host proc[pid]: ..." - no year, so this
# assumes the current year, which is wrong once a window straddles a year boundary.
SYSLOG_TS_RE = re.compile(r"^([A-Za-z]{3}) +(\d{1,2}) (\d{2}:\d{2}:\d{2})")
# nginx error.log: 2026/11/19 15:40:00 [warn] ...
NGINX_ERR_TS_RE = re.compile(r"^(\d{4})/(\d{2})/(\d{2}) (\d{2}:\d{2}:\d{2})")
# EB healthd application.log: leading unix epoch seconds, e.g. 1797452496.181"/path"...
EPOCH_TS_RE = re.compile(r"^(\d{10}(?:\.\d+)?)\"")


def _parse_ts(line):
    m = ISO_TS_RE.search(line)
    if m:
        try:
            return datetime.fromisoformat(m.group(1).replace(" ", "T"))
        except ValueError:
            pass
    m = NGINX_TS_RE.search(line)
    if m:
        day, mon, year, hms = m.groups()
        try:
            return datetime.strptime(f"{year} {mon} {day} {hms}", "%Y %b %d %H:%M:%S")
        except ValueError:
            pass
    m = NGINX_ERR_TS_RE.match(line)
    if m:
        year, mon, day, hms = m.groups()
        try:
            return datetime.strptime(f"{year}-{mon}-{day} {hms}", "%Y-%m-%d %H:%M:%S")
        except ValueError:
            pass
    m = EPOCH_TS_RE.match(line)
    if m:
        try:
            return datetime.fromtimestamp(float(m.group(1)), tz=timezone.utc).replace(tzinfo=None)
        except (ValueError, OverflowError, OSError):
            pass
    m = SYSLOG_TS_RE.match(line)
    if m:
        mon, day, hms = m.groups()
        try:
            return datetime.strptime(f"{datetime.now().year} {mon} {day} {hms}", "%Y %b %d %H:%M:%S")
        except ValueError:
            pass
    return None


def _read_text(path):
    """Full decoded text of path, transparently gunzipping .gz - or None if it
    can't be decoded as UTF-8 text (corrupt gzip included). Callers must skip
    a None rather than ever print the raw bytes (a rotated log is a .gz, and a
    rotated .gz read as plain text prints compressed binary to the terminal)."""
    try:
        opener = gzip.open if path.endswith(".gz") else open
        with opener(path, "rb") as f:
            data = f.read()
    except OSError:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return None


def filter_logs(root_dir, patterns, start, end):
    start_dt = datetime.fromisoformat(start.replace(" ", "T")) if start else None
    end_dt = datetime.fromisoformat(end.replace(" ", "T")) if end else None
    results = []
    files_read = 0
    files_skipped = []
    for dirpath, _dirs, files in os.walk(root_dir):
        for fname in sorted(files):
            path = os.path.join(dirpath, fname)
            if not os.path.isfile(path):
                continue
            text = _read_text(path)
            if text is None:
                files_skipped.append(path)
                continue
            files_read += 1
            for lineno, line in enumerate(text.splitlines(), start=1):
                if patterns and not any(p in line for p in patterns):
                    continue
                if start_dt or end_dt:
                    ts = _parse_ts(line)
                    if ts is not None:
                        if start_dt and ts < start_dt:
                            continue
                        if end_dt and ts > end_dt:
                            continue
                results.append(f"{path}:{lineno}: {line}")
    return results, files_read, files_skipped


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="mode", required=True)

    ex = sub.add_parser("extract", help="Safely extract a downloaded bundle archive.")
    ex.add_argument("archive_path")
    ex.add_argument("dest_dir")

    fl = sub.add_parser("filter", help="Grep + optional time-window filter over extracted files.")
    fl.add_argument("root_dir")
    fl.add_argument("--grep", default="", help="Comma-separated substrings; empty = every line.")
    fl.add_argument("--start", default="")
    fl.add_argument("--end", default="")
    fl.add_argument("--out", default="")

    args = ap.parse_args()

    if args.mode == "extract":
        kind, count = detect_and_extract(args.archive_path, args.dest_dir)
        print(f"extracted {count} file(s) ({kind}) -> {args.dest_dir}")
    elif args.mode == "filter":
        patterns = [p for p in args.grep.split(",") if p] if args.grep else []
        lines, files_read, files_skipped = filter_logs(args.root_dir, patterns, args.start, args.end)
        text = "\n".join(lines) + ("\n" if lines else "")
        for path in files_skipped:
            print(f"skip (not valid text, binary or corrupt): {path}", file=sys.stderr)
        if args.out:
            fd = os.open(args.out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as out:
                out.write(text)
            destination = args.out
        else:
            sys.stdout.write(text)
            destination = "stdout"
        print(
            f"{files_read} file(s) read ({len(files_skipped)} skipped), "
            f"{len(lines)} line(s) in window -> {destination}",
            file=sys.stderr,
        )


if __name__ == "__main__":
    main()

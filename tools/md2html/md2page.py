#!/usr/bin/env python3
"""Makes a local web page from a Markdown file, for reading. The Markdown stays the source; the page is always rebuilt.

The page goes to local/html/ at the top of the repository that holds the file, in the same folders as the original (for a file outside a
repository: local/html/ next to it). Every Markdown file that the page links to gets its page too, so a link never opens a .md file.
A guide whose steps are tables with the columns Step, Run, What it proves, Expected, If it differs becomes a page with one step at a time."""

import argparse
import base64
import hashlib
import html
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import quote, unquote

import document
import step_guide

HERE = Path(__file__).resolve().parent
PAGES = Path("local/html")
IGNORE_LINE = f"/{PAGES}/"
BROWSER = "google-chrome"
WORKERS = 4
MERMAID_FILTER = "mermaid-filter"
NPM_BIN = Path.home() / ".npm-global/bin"
PUPPETEER = '{"args": ["--no-sandbox", "--disable-setuid-sandbox", "--disable-dev-shm-usage"]}'
LINK = re.compile(r'<a href="([^"]*)"([^>]*)>(.*?)</a>', re.S)
IMAGE = re.compile(r'(<img src=")([^"]*)(")')
OUTSIDE = re.compile(r"^(?:[a-z][a-z0-9+.-]*:|//|#)", re.I)


def fail(text):
    sys.exit(f"error: {text}")


def top_of(source):
    """The repository that holds the file, or None."""
    found = subprocess.run(["git", "-C", str(source.parent), "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    return Path(found.stdout.strip()) if found.returncode == 0 else None


def page_of(source):
    base = top_of(source) or source.parent
    return (base / PAGES / source.relative_to(base)).with_suffix(".html")


def ignore_pages(repo):
    """Adds the one ignore line a repository needs, unless its pages are ignored already."""
    if subprocess.run(["git", "-C", str(repo), "check-ignore", "-q", str(PAGES / "x.html")]).returncode == 0:
        return
    target = repo / ".gitignore"
    text = target.read_text() if target.exists() else ""
    target.write_text(text + ("\n" if text and not text.endswith("\n") else "") + IGNORE_LINE + "\n")
    print(f"created: line {IGNORE_LINE} in {target}")


def to_html(text):
    """Markdown to an HTML fragment with pandoc; diagrams only when there are any."""
    command, env = ["pandoc", "--from=gfm", "--to=html", "--no-highlight", "--wrap=none"], dict(os.environ)
    if re.search(r"^```\s*mermaid", text, re.M):
        env["PATH"] = f"{NPM_BIN}:{env.get('PATH', '')}"
        command += ["--filter", MERMAID_FILTER]
    with tempfile.TemporaryDirectory() as work:
        (Path(work) / ".puppeteer.json").write_text(PUPPETEER)
        done = subprocess.run(command, input=text, capture_output=True, text=True, cwd=work, env=env)
    if done.returncode:
        raise RuntimeError(done.stderr.strip())
    return done.stdout


def fix_links(body, source, target):
    """Points .md links at their pages and other local links at the original files. Returns the body, the linked sources, the missing ones."""
    linked, missing = [], []

    def local(address):
        path, _, anchor = html.unescape(address).partition("#")
        return Path(os.path.normpath(source.parent / unquote(path))), f"#{anchor}" if anchor else ""

    def relative(path):
        return html.escape(quote(os.path.relpath(path, target.parent)))

    def link(match):
        address, rest, label = match.groups()
        if OUTSIDE.match(address):
            return match[0] if address.startswith("#") else f'<a href="{address}"{rest} target="_blank" rel="noopener">{label}</a>'
        path, anchor = local(address)
        if not path.exists():
            missing.append(address)
            return f'<span class="missing" title="This file does not exist">{label}</span>'
        if path.suffix == ".md":
            linked.append(path.resolve())
            path = page_of(path.resolve())
        return f'<a href="{relative(path)}{html.escape(anchor)}"{rest}>{label}</a>'

    def image(match):
        return match[0] if OUTSIDE.match(match[2]) else match[1] + relative(local(match[2])[0]) + match[3]

    return IMAGE.sub(image, LINK.sub(link, body)), linked, missing


def render(source):
    """Builds one page. Returns what happened, the page, the linked sources and the missing links."""
    text, target = source.read_text(), page_of(source)
    kind = step_guide if step_guide.matches(text) else document
    title, menu, body = kind.build(text, to_html, source.stem)
    body, linked, missing = fix_links(body, source, target)
    script = (HERE / f"{kind.__name__}.js").read_text()
    values = {
        "KIND": kind.__name__, "TITLE": html.escape(title), "SOURCE": html.escape(str(source), quote=True), "MENU": menu, "BODY": body,
        "STYLE": (HERE / "page.css").read_text(), "SCRIPT": script,
        "HASH": base64.b64encode(hashlib.sha256(script.encode()).digest()).decode(),
    }
    page = re.sub(r"\{\{([A-Z]+)\}\}", lambda m: values[m[1]], (HERE / "page.html").read_text())
    if target.exists() and target.read_text() == page:
        return "already up to date", target, linked, missing
    state = "updated" if target.exists() else "created"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(page)
    return state, target, linked, missing


def build_all(first):
    """Builds the page and, link by link, the pages of all linked files."""
    seen, waiting, repos, counts, failed = {first}, [first], set(), {}, False

    def attempt(source):
        try:
            return render(source)
        except (RuntimeError, ValueError, OSError) as problem:
            return "failed", source, [], [str(problem)]

    with ThreadPoolExecutor(WORKERS) as pool:
        while waiting:
            for repo in {top_of(s) for s in waiting} - repos - {None}:
                ignore_pages(repo)
                repos.add(repo)
            results, sources, waiting = list(pool.map(attempt, waiting)), waiting, []
            for source, (state, target, linked, missing) in zip(sources, results):
                if state == "failed":
                    failed = True
                    print(f"error: {source}: {missing[0]}", file=sys.stderr)
                    continue
                if source == first:
                    print(f"{state}: {target}")
                else:
                    counts[state] = counts.get(state, 0) + 1
                for address in missing:
                    print(f"warning: {source.name} links to a file that does not exist: {address}")
                for other in linked:
                    if other not in seen:
                        seen.add(other)
                        waiting.append(other)
    if counts:
        print("linked pages: " + ", ".join(f"{n} {state}" for state, n in sorted(counts.items())))
    return not failed


def open_page(page):
    if not shutil.which(BROWSER):
        fail(f"{BROWSER} is not installed; open {page} in your browser")
    # The browser keeps running and writes messages of its own, so it gets its own session and no terminal
    quiet = subprocess.DEVNULL
    subprocess.Popen([BROWSER, page.as_uri()], stdin=quiet, stdout=quiet, stderr=quiet, start_new_session=True)
    print("opened in Chrome; this terminal is free")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("file", type=Path, help="the Markdown file to read")
    parser.add_argument("--open", action="store_true", help="also open the page in Chrome")
    args = parser.parse_args()
    source = args.file.resolve()
    if source.suffix != ".md" or not source.is_file():
        fail(f"not a Markdown file: {args.file}")
    if not shutil.which("pandoc"):
        fail("pandoc is not installed")
    if not build_all(source):
        sys.exit(1)
    if args.open:
        open_page(page_of(source))


if __name__ == "__main__":
    main()

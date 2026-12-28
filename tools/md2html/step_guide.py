"""The page of a step-by-step guide: every step in the menu, one step at a time on the rest of the screen."""

import html
import re

HEADER = "| Step | Run | What it proves | Expected | If it differs |"
ROW = re.compile(r"^\| \*\*(\d+)\*\*<br>(?:.+?) &middot; \[.\] \| (.+?)<br>Acts on: ([^|]+?) \| (.+) \|$")
CASE_START = re.compile(r"(?<=\.) (?=`|[Ee]xit `|Port |Other: |Another |Still |After )")
OPTIONAL = "only if"


def matches(text):
    return HEADER in text


def split_outside_code(text, mark):
    """Splits text at mark, but never inside a `code` span or parentheses."""
    parts, start, code, depth, i = [], 0, False, 0, 0
    while i < len(text):
        c = text[i]
        if c == "`":
            code = not code
        elif not code:
            depth += (c == "(") - (c == ")")
            if depth == 0 and text.startswith(mark, i):
                parts.append(text[start:i])
                i += len(mark)
                start = i
                continue
        i += 1
    return parts + [text[start:]]


def step_links(text):
    """`row N` of the Markdown table is `step N` on the page, with a link."""
    text = re.sub(r"\b([Rr])ow (\d+)\b", lambda m: f'<a href="#step-{m[2]}">{"Step" if m[1] == "R" else "step"} {m[2]}</a>', text)
    return re.sub(r"\b([Rr])ows (?=\d)", lambda m: "Steps " if m[1] == "R" else "steps ", text)


def inline(text):
    """The Markdown a step uses: code, bold, italic, links."""
    out = []
    for part in re.split(r"(`[^`]+`)", text):
        if part.startswith("`") and len(part) > 2:
            out.append(f"<code>{html.escape(part[1:-1])}</code>")
            continue
        part = html.escape(part, quote=False)
        part = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", r'<a href="\2">\1</a>', part)
        part = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", part)
        part = re.sub(r"\*(.+?)\*", r"<em>\1</em>", part)
        out.append(step_links(part))
    return "".join(out)


def capital(text):
    return text[:1].upper() + text[1:]


def cases(text):
    """'If it differs' as pairs of: what you see, what to do."""
    rows = []
    for case in CASE_START.split(text):
        case = case.strip().rstrip(".")
        parts = split_outside_code(case, ": ")
        when, do = (parts[0], ": ".join(parts[1:])) if len(parts) > 1 else ("Any other result", case)
        when = "Any other result" if when == "Other" else when
        rows.append(f"<dt>{inline(capital(when))}</dt><dd>{inline(capital(do))}</dd>")
    return "".join(rows)


def step(number, run, where, proves, expected, differs, part):
    """The menu entry and the panel of one step."""
    whole = re.fullmatch(r"`([^`]+)`", run)
    if whole:
        action = f'<div class="command"><pre>{html.escape(whole[1])}</pre><button type="button" class="copy">Copy</button></div>'
    else:
        action = f'<p class="action">{inline(capital(run))}</p>'
    server = '<span class="tag">Acts on the server</span>' if where.startswith("Host") else ""
    skip = '<button type="button" class="skip">Skip this step</button>' if proves.startswith(OPTIONAL) else ""
    results = "".join(f"<li>{inline(capital(e))}</li>" for e in split_outside_code(expected, "; "))
    entry = f'<li><a href="#step-{number}"><b>{number}</b><span>{inline(capital(proves))}</span></a></li>'
    # A link inside a link is not allowed, so the menu keeps only the words
    entry = re.sub(r'(<span>.*)<a href="[^"]*">(.*?)</a>(.*</span>)', r"\1\2\3", entry)
    panel = (
        f'<article class="panel" id="step-{number}" data-key="{number} {html.escape(run)}">'
        f'<p class="place">{html.escape(part)} {server}</p><h2><b>{number}</b> {inline(capital(proves))}</h2>{action}'
        f'<div class="results"><section class="good"><h3>You should see</h3><ul>{results}</ul></section>'
        f'<section class="bad"><h3>If it looks different</h3><dl>{cases(differs)}</dl></section></div>'
        f'<div class="buttons"><button type="button" class="done">Done, next step</button>{skip}'
        '<button type="button" class="undo">Not done</button>'
        '<button type="button" class="upto">Mark all steps up to here as done</button></div></article>'
    )
    return entry, panel


def build(text, to_html, _name):
    """Returns title, menu and body. The text under headings before the first step is the 'Before you start' panel."""
    title, notes, part, last, menu, panels, in_part = "Guide", [], "", 0, [], [], None
    for line in text.splitlines():
        if line.startswith("# "):
            title = line[2:]
        elif re.match(r"#{2,4} ", line):
            part = line.lstrip("# ")
        elif line.startswith("| **"):
            row = ROW.match(line)
            cells = split_outside_code(row[4], " | ") if row else []
            if len(cells) != 3:
                raise ValueError(f"cannot read this step: {line[:80]}")
            if int(row[1]) != last + 1:
                raise ValueError(f"step {row[1]} comes after step {last}")
            last += 1
            entry, panel = step(last, row[2], row[3], *cells, part)
            if part != in_part:
                menu.append(f"{'</ol>' if in_part is not None else ''}<h2>{html.escape(part)}</h2><ol>")
                in_part = part
            menu.append(entry)
            panels.append(panel)
        elif part and not last and not line.startswith("|"):
            notes.append(line)
    if not last:
        raise ValueError("no steps found")
    start = (
        f'<article class="panel" id="start"><h2>Before you start</h2><div class="prose">{step_links(to_html(chr(10).join(notes)))}</div>'
        '<div class="buttons"><button type="button" class="begin">Go to the current step</button></div></article>'
    )
    top = (
        '<progress id="bar" value="0"></progress><p id="count"></p><p><a href="#start">Before you start</a></p>'
        + "".join(menu) + '</ol><button type="button" id="reset">Clear all ticks</button>'
    )
    return title, top, start + "".join(panels)

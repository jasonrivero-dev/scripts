"""The page of any other document: the headings as a menu, the text on the rest of the screen, tables of steps as cards."""

import html
import re

TABLE = re.compile(r"<table[^>]*>.*?</table>", re.S)
CELL = re.compile(r"<t[hd][^>]*>(.*?)</t[hd]>", re.S)
PRE = re.compile(r"(<pre[^>]*>.*?</pre>)", re.S)
TICK = re.compile(r"\[( |x|X)\]")
ACTIONS = ("Command", "Run", "Command or action", "Action", "What to do")
NUMBERS = ("Step", "#")
EXPECTED, DIFFERS, STATUS, WHERE = "Expected", "If it differs", "Status", "Where"
VALUE = re.compile(r"(?:([^<:]+): )?<code>((?:(?!</?code>).)*)</code>", re.S)
MENU_LEVELS = "23"


def plain(text):
    return html.unescape(re.sub(r"<[^>]+>", "", text)).strip()


def box(label, values):
    name = f'<span class="label">{label}</span>' if label else ""
    lines = "\n".join(values)
    return f'<div class="command">{name}<pre>{lines}</pre><button type="button" class="copy">Copy</button></div>'


def action_html(cell):
    """Lines of code, with or without `label:` before the first, become one copy box; other lines stay text."""
    parts, label, values = [], "", []
    for line in re.split(r"<br\s*/?>", cell):
        code = VALUE.fullmatch(line.strip())
        if values and (not code or code[1]):
            parts.append(box(label, values))
            label, values = "", []
        if code:
            label = label or code[1] or ""
            values.append(code[2])
        else:
            parts.append(f'<div class="action">{line.strip()}</div>')
    return "".join(parts) + (box(label, values) if values else "")


def card(names, cells):
    row = dict(zip(names, cells))
    number = next((row.pop(n) for n in NUMBERS if n in row), "")
    action = row.pop(next(n for n in ACTIONS if n in row))
    expected, differs, status = row.pop(EXPECTED), row.pop(DIFFERS, ""), row.pop(STATUS, "")
    where = row.pop(WHERE, "")
    place = f'<p class="where">{WHERE}: {where}</p>' if plain(where) else ""
    upto = ""
    tick = TICK.fullmatch(plain(status))
    if tick:
        mark = f'<input type="checkbox" class="tick"{" checked" if tick[1] != " " else ""} aria-label="Step {html.escape(plain(number))} done">'
        upto = '<button type="button" class="upto">Mark all steps up to here as done</button>'
    else:
        mark = f"<span>{status}</span>" if plain(status) else ""
    action = action_html(action)
    facts = "".join(f"<span>{html.escape(n)}: {c}</span>" for n, c in row.items() if plain(c))
    facts = f'<p class="facts">{facts}</p>' if facts else ""
    bad = f'<section class="bad"><h3>If it looks different</h3><p>{differs}</p></section>' if plain(differs) else ""
    return (
        f'<article class="card"><b class="number">{number}</b><div>{place}{action}{facts}</div><div class="mark">{mark}</div>'
        f'<div class="results"><section class="good">{upto}<h3>You should see</h3><p>{expected}</p></section>{bad}</div></article>'
    )


def table(match):
    """A table of steps becomes cards; any other table stays a table."""
    rows = [CELL.findall(r) for r in re.findall(r"<tr[^>]*>(.*?)</tr>", match[0], re.S)]
    names = [plain(c) for c in rows[0]] if rows else []
    if EXPECTED in names and any(n in names for n in ACTIONS):
        return "".join(card(names, r) for r in rows[1:])
    return f'<div class="wide">{re.sub(r"<colgroup>.*?</colgroup>", "", match[0], flags=re.S)}</div>'


def build(text, to_html, name):
    body = to_html(text)
    first = re.search(r"<h1[^>]*>(.*?)</h1>", body, re.S)
    body = PRE.sub(r'<div class="command">\1<button type="button" class="copy">Copy</button></div>', body)
    body = TABLE.sub(table, body)
    heads = re.findall(rf'<h([{MENU_LEVELS}]) id="([^"]+)">(.*?)</h\1>', body, re.S)
    menu = "".join(f'<li class="level{level}"><a href="#{ref}">{html.escape(plain(label))}</a></li>' for level, ref, label in heads)
    reset = '<button type="button" id="reset">Clear all ticks</button>' if 'class="tick"' in body else ""
    return plain(first[1]) if first else name, f"<ol>{menu}</ol>{reset}", f'<article class="prose">{body}</article>'

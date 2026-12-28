"""The page of any other document: the headings as a menu, the text on the rest of the screen, tables of steps as cards."""

import html
import re

TABLE = re.compile(r"<table[^>]*>.*?</table>", re.S)
CELL = re.compile(r"<t[hd][^>]*>(.*?)</t[hd]>", re.S)
PRE = re.compile(r"(<pre[^>]*>.*?</pre>)", re.S)
TICK = re.compile(r"\[( |x|X)\]")
ACTIONS = ("Command", "Run", "Command or action", "Action", "What to do")
NUMBERS = ("Step", "#")
EXPECTED, DIFFERS, STATUS = "Expected", "If it differs", "Status"
MENU_LEVELS = "23"


def plain(text):
    return html.unescape(re.sub(r"<[^>]+>", "", text)).strip()


def card(names, cells):
    row = dict(zip(names, cells))
    number = next((row.pop(n) for n in NUMBERS if n in row), "")
    action = row.pop(next(n for n in ACTIONS if n in row))
    expected, differs, status = row.pop(EXPECTED), row.pop(DIFFERS, ""), row.pop(STATUS, "")
    tick = TICK.fullmatch(plain(status))
    if tick:
        mark = f'<input type="checkbox" class="tick"{" checked" if tick[1] != " " else ""} aria-label="Step {html.escape(plain(number))} done">'
    else:
        mark = f"<span>{status}</span>" if plain(status) else ""
    command = re.fullmatch(r"<code>(.*)</code>", action, re.S)
    if command and "<code>" not in command[1]:
        action = f'<div class="command"><pre>{command[1]}</pre><button type="button" class="copy">Copy</button></div>'
    else:
        action = f'<div class="action">{action}</div>'
    facts = "".join(f"<span>{html.escape(n)}: {c}</span>" for n, c in row.items() if plain(c))
    bad = f'<section class="bad"><h3>If it looks different</h3><p>{differs}</p></section>' if plain(differs) else ""
    return (
        f'<article class="card"><div class="mark"><b>{number}</b>{mark}</div><div>{action}<p class="facts">{facts}</p>'
        f'<div class="results"><section class="good"><h3>You should see</h3><p>{expected}</p></section>{bad}</div></div></article>'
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
    return plain(first[1]) if first else name, f"<ol>{menu}</ol>", f'<article class="prose">{body}</article>'

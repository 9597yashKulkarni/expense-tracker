"""PDF text boxes -> table cells, for statements of banks without their own parser.

Columns come from the header row's position on the page, or from where the values line up when no
header is recognised (the user then says which column is which).
"""

from dataclasses import dataclass

from ..jsre import I, rx, squash
from .row_utils import classify_header, find_header, is_title_row, normalize_date

_AMOUNT = rx(r"^[-+(]?\s*(?:Rs\.?|INR|₹)?\s*\d[\d,]*\.\d{1,2}\)?\s*(?:\(?(?:cr|dr)\)?\.?)?$", I)
_MARKER = rx(r"^\(?(?:cr|dr)\)?\.?$", I)
_DATE_LEAD = rx(
    r"^(\d{1,2}[./-]\d{1,2}[./-]\d{2,4}|\d{4}-\d{2}-\d{2}|\d{1,2}[ /-]?[A-Za-z]{3,9}[ /,-]*\d{2,4}"
    r"|[A-Za-z]{3,9} \d{1,2}, ?\d{4})(?=\s|$)"
)
_NOISE = rx(r"^(?:page\b|\d+\s*(?:of|/)\s*\d+$|\*{3,}|-{4,}|_{4,}|(?:grand |page )?total\b|closing bal)", I)
_AMOUNT_ROLES = {"withdrawal", "deposit", "amount", "combined", "balance"}
_DATE_ROLES = {"date", "valueDate"}


@dataclass
class Box:
    x0: float
    x1: float
    text: str


@dataclass
class Line:
    page: int
    y: float
    height: float
    boxes: list


@dataclass
class Table:
    cells: list  # first row holds the column titles
    has_header: bool


def page_lines(items, page: int) -> list:
    """Boxes grouped into visual lines. Words of one cell are joined, separate cells stay apart."""
    items = sorted(
        (i for i in items if "".join(i.text).strip()), key=lambda i: (-i.y, i.x)
    )
    lines = []
    for item in items:
        if not lines or abs(lines[-1].y - item.y) > max(2, (item.height or 8) * 0.45):
            lines.append(Line(page, item.y, item.height or 8, []))
        text = "".join(item.text)
        lines[-1].boxes.append(Box(item.x, item.x + item.width * item.scale, text))
    for line in lines:
        line.boxes = _cells_of(line.boxes)
    return lines


def _cells_of(boxes) -> list:
    out = []
    for box in sorted(boxes, key=lambda b: b.x0):
        char = (box.x1 - box.x0) / len(box.text) if box.x1 > box.x0 else 4
        if out and box.x0 - out[-1].x1 <= char * 0.7 and not _is_value(out[-1].text):
            space = " " if box.x0 - out[-1].x1 > char * 0.2 else ""
            out[-1] = Box(out[-1].x0, box.x1, out[-1].text + space + box.text)
        else:
            out.append(box)
    return [part for box in out for part in _split(box)]


def _is_value(text) -> bool:
    return bool(_AMOUNT.search(text.strip()))


def _split(box) -> list:
    """Text-only PDFs draw a whole row as one box: split at wide gaps and after a leading date."""
    char = (box.x1 - box.x0) / len(box.text)
    parts = []
    for m in rx(r"\S+(?: \S+)*").finditer(box.text):
        start, text = m.start(), m[0]
        while (lead := _DATE_LEAD.search(text)) and normalize_date(lead[1]) and len(lead[1]) < len(text):
            parts.append((start, lead[1]))
            rest = text[len(lead[1]) :]
            start += len(text) - len(rest.lstrip())
            text = rest.lstrip()
        parts.append((start, text))
    return [Box(box.x0 + s * char, box.x0 + (s + len(t)) * char, t) for s, t in parts]


def _merge_overlaps(boxes) -> list:
    out = []
    for b in sorted(boxes, key=lambda b: b.x0):
        if out and b.x0 < out[-1].x1:
            out[-1] = Box(out[-1].x0, max(out[-1].x1, b.x1), squash(f"{out[-1].text} {b.text}"))
        else:
            out.append(Box(b.x0, b.x1, b.text))
    return out


def _header_columns(lines):
    """(columns, index after the header). One line if possible, else a header wrapped over up to three."""
    for size in (1, 2, 3):
        for i in range(len(lines) - size + 1):
            part = lines[i : i + size]
            close = all(
                a.page == b.page and a.y - b.y <= 2 * a.height for a, b in zip(part, part[1:])
            )
            if not close or any(
                normalize_date(b.text) or _is_value(b.text) for line in part for b in line.boxes
            ):
                continue
            columns = _merge_overlaps([b for line in part for b in line.boxes])
            if len(find_header([[c.text for c in columns]])[1]) >= 3:
                return columns, i + size
    return None, 0


def _value_columns(lines):
    """No header recognised: columns are the places where the values of dated rows line up."""
    rows = [
        line.boxes
        for line in lines
        if normalize_date(line.boxes[0].text) or (len(line.boxes) > 1 and normalize_date(line.boxes[1].text))
        if any(_is_value(b.text) for b in line.boxes)
    ]
    if len(rows) < 2:
        return None
    return [Box(c.x0, c.x1, "") for c in _merge_overlaps([b for boxes in rows for b in boxes])]


def _unknown_titles(lines, columns) -> list:
    """Titles in words we do not know: the line above the first dated row, so a match can be remembered."""
    titles = [""] * len(columns)
    first = next((i for i, line in enumerate(lines) if any(normalize_date(b.text) for b in line.boxes[:2])), 0)
    above = lines[first - 1] if first else None
    if above and above.page == lines[first].page and is_title_row([b.text for b in above.boxes]):
        for box in above.boxes:
            i = min(range(len(columns)), key=lambda i: _distance(box, columns[i]))
            titles[i] = squash(f"{titles[i]} {box.text}")
    return titles


def _distance(box, column) -> float:
    overlap = min(box.x1, column.x1) - max(box.x0, column.x0)
    edges = min(abs(box.x0 - column.x0), abs(box.x1 - column.x1))
    centre = abs(box.x0 + box.x1 - column.x0 - column.x1) / 2
    return min(edges, centre) - (1000 if overlap > 0 else 0)


def _place(boxes, columns, roles) -> list:
    """Values only go to columns of their own kind, so a long narration cannot displace an amount."""
    cells = [""] * len(columns)
    last_amount = None
    for box in boxes:
        text = box.text.strip()
        if _MARKER.search(text) and last_amount is not None and "direction" not in roles.values():
            cells[last_amount] += f" {text}"
            continue
        kinds = None
        if _is_value(text):
            kinds = _AMOUNT_ROLES
        elif normalize_date(text):
            kinds = _DATE_ROLES
        options = [i for i in range(len(columns)) if roles.get(i) in kinds] if kinds else []
        if not options:
            taken = _AMOUNT_ROLES | _DATE_ROLES
            options = [i for i in range(len(columns)) if roles.get(i) not in taken] or range(len(columns))
        order = sorted(options, key=lambda i: _distance(box, columns[i]))
        if _is_value(text):
            i = next((i for i in order if not cells[i]), None)
            if i is None:
                continue
            last_amount = i
            cells[i] = text
        else:
            cells[order[0]] = squash(f"{cells[order[0]]} {text}")
    return cells


def build_table(lines, roles=None) -> Table | None:
    """`roles` ({role: column index}) is the user's own matching of the same columns."""
    lines = [line for line in lines if line.boxes]
    columns, start = _header_columns(lines)
    has_header = columns is not None
    columns = columns or _value_columns(lines)
    if not columns:
        return None
    titles = [c.text for c in columns] if has_header else _unknown_titles(lines, columns)
    if roles:
        by_index = {i: role for role, i in roles.items()}
    else:
        by_index = {}
        for i, title in enumerate(titles if has_header else []):
            role = classify_header(title)
            if role and role not in by_index.values():
                by_index[i] = role
    date_at = next((i for i, r in by_index.items() if r == "date"), None)
    amounts = [i for i, r in by_index.items() if r in _AMOUNT_ROLES]
    texts = [i for i, r in by_index.items() if r in ("payee", "note")]

    out, last = [], None
    for line in lines[start:]:
        text = " ".join(b.text for b in line.boxes)
        if _NOISE.search(text) or [b.text for b in line.boxes] == titles:
            last = None
            continue
        cells = _place(line.boxes, columns, by_index)
        dated = any(normalize_date(b.text) for b in line.boxes[:3])
        if dated and (date_at is None or cells[date_at]):
            out.append(cells)
            last = line
            continue
        near = last and last.page == line.page and last.y - line.y <= 2.5 * line.height
        filled = [i for i, c in enumerate(cells) if c]
        wraps = near and all(
            i in texts or (i in amounts and not any(out[-1][a] for a in amounts)) or by_index.get(i) == "ref"
            for i in filled
        )
        if wraps:
            out[-1] = [squash(f"{a} {b}") if b else a for a, b in zip(out[-1], cells)]
            last = line
        elif near and not all(i in texts for i in filled):
            last = None
    return Table([titles, *out], has_header)

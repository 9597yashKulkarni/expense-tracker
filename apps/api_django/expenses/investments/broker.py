"""Broker holdings export (rows of cells) -> holdings, driven by the header row."""

from ..jsre import I, rx
from .broker_columns import SYNONYMS
from .common import ParsedHolding, import_key_for, infer_holding_type, is_isin, parse_number, round_to

BROKER_LABELS = {
    "zerodha": "Zerodha",
    "groww": "Groww",
    "upstox": "Upstox",
    "icici_direct": "ICICI Direct",
    "hdfc_securities": "HDFC Securities",
    "other": "Broker",
}
_NAMED_IN_TITLE = [
    ("zerodha", r"zerodha|kite|console"),
    ("groww", r"groww"),
    ("upstox", r"upstox"),
    ("icici_direct", r"icici direct|icicidirect"),
    ("hdfc_securities", r"hdfc securities"),
]
_TOTAL_ROW = rx(r"^(total|grand total|sub ?total|net|summary|equity|mutual funds?)$", I)
_HEADER_SEARCH_ROWS = 60


def _norm(cell) -> str:
    return rx(r"[^a-z0-9]+").sub(" ", str("" if cell is None else cell).lower()).strip()


def _blank(cell) -> bool:
    return cell is None or str(cell).strip() == ""


def map_header(cells):
    """Column index per field, or None unless there is a quantity and a name, symbol or ISIN."""
    cols = [_norm(c) for c in cells]

    def find(field, skip=()):
        for title in SYNONYMS[field]:
            for i, c in enumerate(cols):
                if c == title and i not in skip:
                    return i
        return None

    m = {f: find(f) for f in ("isin", "qty", "avg", "price", "cost", "value")}
    m["name"] = find("name", skip=set(m.values()))
    m["symbol"] = find("symbol", skip={m["name"]})
    if m["name"] is None:
        m["name"] = m["symbol"]
    m["pledged"] = [i for i, c in enumerate(cols) if c.startswith("quantity pledged")]
    if m["qty"] is None or (m["name"] is None and m["isin"] is None):
        return None
    return m


def _find_header(rows):
    for i, cells in enumerate(rows[:_HEADER_SEARCH_ROWS]):
        if sum(not _blank(c) for c in cells) < 3:
            continue
        m = map_header(cells)
        if m and any(m[f] is not None for f in ("avg", "price", "value", "cost")):
            return i, m
    return None


def detect_broker(header_cells, preamble="") -> str:
    title = _norm(preamble)
    for broker, pattern in _NAMED_IN_TITLE:
        if rx(pattern).search(title):
            return broker
    cols = {_norm(c) for c in header_cells}
    if "quantity available" in cols or {"instrument", "cur val"} <= cols:
        return "zerodha"
    if {"stock name", "average buy price"} <= cols:
        return "groww"
    if {"stock symbol", "value at market price"} <= cols:
        return "icici_direct"
    return "other"


def _positive(n):
    return n if n is not None and n > 0 else None


def parse_broker_rows(rows, today, broker_hint=None):
    """{'holdings', 'broker', 'warnings', 'skipped'}, or None when the sheet has no holdings table."""
    found = _find_header(rows)
    if not found:
        return None
    index, columns = found
    preamble = " ".join(str(c) for r in rows[:index] for c in r)
    broker = broker_hint or detect_broker(rows[index], preamble)
    holdings, skipped, pledged_used = [], 0, False

    for row in rows[index + 1 :]:
        if all(_blank(c) for c in row):
            continue

        def cell(field):
            i = columns[field]
            return row[i] if i is not None and i < len(row) else None

        def text(field):
            return "" if cell(field) is None else str(cell(field)).strip()

        isin = text("isin").upper()
        isin = isin if is_isin(isin) else None
        symbol = text("symbol")
        name = text("name") or symbol or isin
        qty = parse_number(cell("qty"))
        if not name or _TOTAL_ROW.search(name) or qty is None:
            skipped += 1
            continue
        for i in columns["pledged"]:
            pledged = parse_number(row[i]) if i < len(row) else None
            if pledged:
                qty += pledged
                pledged_used = True
        if qty <= 0:
            skipped += 1
            continue

        value = _positive(parse_number(cell("value")))
        price = _positive(parse_number(cell("price")))
        if not price and value:
            price = _positive(round_to(value / qty, 4))
        avg = _positive(parse_number(cell("avg")))
        cost = _positive(parse_number(cell("cost"))) or (round_to(avg * qty) if avg else None)
        kind = infer_holding_type(isin, name)
        holdings.append(
            ParsedHolding(
                name=name,
                isin=isin,
                symbol=symbol or None,
                holding_type="stock" if kind == "other" else kind,
                quantity=round_to(qty, 6),
                unit_price=price,
                price_as_of=today if price else None,
                cost_value=cost,
                market_value=round_to(price * qty) if price else None,
                broker=BROKER_LABELS.get(broker),
                folio=None,
                section="demat",
                import_key=import_key_for(kind, isin, name, symbol=None if isin else symbol),
            )
        )
    warnings = []
    if pledged_used:
        warnings.append("Pledged quantities were added to the available quantity")
    if not holdings:
        warnings.append("The table had a header but no holdings rows")
    return {"holdings": holdings, "broker": broker, "warnings": warnings, "skipped": skipped}


def parse_broker_workbook(sheets, today, broker_hint=None):
    """Every sheet with a holdings table. Zerodha's "Combined" sheet repeats the others, so it is skipped."""
    parsed = [(name, parse_broker_rows(rows, today, broker_hint)) for name, rows in sheets]
    parsed = [(name, p) for name, p in parsed if p]
    if not parsed:
        return None
    if len(parsed) > 1:
        parsed = [(n, p) for n, p in parsed if "combined" not in n.lower()] or parsed
    by_key = {h.import_key: h for _, p in parsed for h in p["holdings"]}
    return {
        "holdings": list(by_key.values()),
        "broker": parsed[0][1]["broker"],
        "warnings": [w for _, p in parsed for w in p["warnings"]],
        "skipped": sum(p["skipped"] for _, p in parsed),
        "sheets": [name for name, _ in parsed],
    }

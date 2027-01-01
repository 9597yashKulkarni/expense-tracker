"""Statement text -> rows: detected bank first, generic line rules only as the last fallback."""

from ..jsre import I, rx, split_lines, squash
from .balance_chain import PARSER_VERSION, parse_chain_text
from .bank_formats import AUTO_FORMAT, BANK_LABELS, detect_banks, format_by_id
from .pdf_table import build_table
from .row_utils import direction_from_text, find_header, is_title_row, normalize_date, parse_amount, read_table
from .scb import parse_scb_statement
from .summary import build_parse_summary, table_stats


def parse_statement_text(text) -> dict:
    body = text or ""
    for d in detect_banks(body):
        if d["bank"] == "scb":
            result = parse_scb_statement(body)
        else:
            result = parse_chain_text(body, format_by_id(d["bank"]))
        # A matching header is enough; branding alone needs rows that validate against the balance.
        enough = len(result["rows"]) >= 1 if d["header"] else result["stats"]["chain"] >= 3
        if enough:
            summary = build_parse_summary(
                result["rows"],
                d["bank"],
                detection=d,
                stats=result["stats"],
                opening=result["openingBalance"],
                closing=result["closingBalance"],
            )
            return {
                "rows": result["rows"],
                "issues": result["issues"],
                "bank": d["bank"],
                "detection": d,
                "summary": summary,
            }

    for bank, applies, line_filter, reader in _LEGACY:
        if not applies.search(body):
            continue
        rows = _read_lines(body, line_filter, reader)
        if len(rows) >= 3:
            return {"rows": rows, "bank": bank, "summary": build_parse_summary(rows, "legacy")}
    rows = _read_lines(body, rx(r"^.{10,}", 0), _bank_line, trim=True)
    bank = "generic" if rows else "unknown"
    return {"rows": rows, "bank": bank, "summary": build_parse_summary(rows, bank)}


def parse_statement_pdf(pdf, columns=None) -> dict:
    """The bank's own parser first. When it finds nothing solid, any layout whose rows agree with the
    running balance is accepted, then a table with a recognisable header. `columns` is the user's own
    matching and overrides all of it."""
    if columns:
        return _from_table(build_table(pdf.lines, columns), columns)

    known = parse_statement_text(pdf.text)
    recognised = known["summary"]["bank"] not in ("legacy", "generic", "unknown")
    confirmed = known["summary"]["balanceChecked"] if recognised else 0
    if recognised and confirmed >= len(known["rows"]) / 2:
        return known

    table = build_table(pdf.lines)
    options = [_from_chain(pdf.text), _from_chain(pdf.layout)]
    if table and table.has_header:
        options.append(_from_table(table))
    best = max(options, key=lambda o: o["summary"]["balanceChecked"])
    checked = best["summary"]["balanceChecked"]
    if checked >= 3 and checked > confirmed and checked >= len(best["rows"]) * 0.6:
        return {**best, "table": table}
    if not recognised and table and table.has_header and options[-1]["rows"]:
        return {**options[-1], "table": table}
    return {**known, "table": table}


def _from_chain(text) -> dict:
    result = parse_chain_text(text, AUTO_FORMAT)
    summary = build_parse_summary(
        result["rows"],
        "auto",
        detection={"header": False, "layout": "running balance"},
        stats=result["stats"],
        opening=result["openingBalance"],
        closing=result["closingBalance"],
    )
    return _automatic(result["rows"], result["issues"], summary, text)


def _from_table(table, columns=None) -> dict:
    rows, unread = read_table(table.cells[1:] if columns else table.cells, columns) if table else ([], [])
    summary = build_parse_summary(
        rows,
        "auto",
        detection={"header": True, "layout": "matched columns" if columns else "table columns"},
        stats=table_stats(rows, unread),
        closing=rows[-1]["balance"] if rows else None,
    )
    # Stored cells are re-read by the spreadsheet reader.
    rows = [{**r, "bank": "excel", "parserVersion": PARSER_VERSION} for r in rows]
    return {**_automatic(rows, unread, summary), "table": table}


def _automatic(rows, issues, summary, text="") -> dict:
    brand = next((d["bank"] for d in detect_banks(text) if d["brand"]), None)
    if brand:
        summary["bankLabel"] = BANK_LABELS[brand]
    return {"rows": rows, "issues": issues, "bank": "auto", "summary": summary}


def table_preview(cells) -> dict | None:
    """What the user needs to match columns: titles, a few dated rows and today's guess."""
    header_idx, roles = find_header(cells)
    dated = [r for r in cells[header_idx + 1 :] if any(normalize_date(c) for c in r[:4])][:5]
    if not dated:
        return None
    width = min(max(map(len, dated)), 40)
    titles = cells[header_idx] if roles else []
    first = next(i for i, r in enumerate(cells) if r is dated[0])
    if not roles and first and is_title_row(cells[first - 1]):
        titles = cells[first - 1]
    text = [[_cell_text(r[i]) if i < len(r) else "" for i in range(width)] for r in (titles, *dated)]
    return {"titles": text[0], "sample": text[1:], "columns": {k: v for k, v in roles.items() if v < width}}


def _cell_text(value) -> str:
    if value is None:
        return ""
    return (normalize_date(value) or "" if hasattr(value, "year") else str(value))[:80]


def _row(line, date_match, amount_match, direction):
    booked_at = normalize_date(date_match[1])
    amount = parse_amount(amount_match[1])
    if not booked_at or not amount:
        return None
    rest = line.replace(date_match[0], "", 1).replace(amount_match[0], "", 1)
    row = {"bookedAt": booked_at, "amount": amount, "direction": direction}
    payee = squash(rest)[:200]
    if payee:
        row["payee"] = payee
    row["rawText"] = line[:500]
    return row


def _bank_line(line):
    date_match = rx(r"(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}-\d{2}-\d{2})").search(line) or rx(
        r"(\d{1,2} [A-Za-z]{3} \d{4})"
    ).search(line)
    marked = rx(r"([\d,]+\.\d{2})\s*(CR|DR)?", I).search(line)
    amount_match = marked or rx(r"(?:Rs\.?|INR|₹)\s*([\d,]+(?:\.\d{2})?)", I).search(line)
    if not date_match or not amount_match:
        return None
    suffix = (marked[2] or "") if marked else ""
    direction = direction_from_text(f"{line} {suffix}", amount_match[0])
    return _row(line, date_match, amount_match, direction)


def _sbi_line(line):
    """SBI: DD-MM-YYYY, narration, then an amount with a Dr/Cr suffix."""
    date_match = rx(r"(\d{2}-\d{2}-\d{4}|\d{2}\/\d{2}\/\d{4})").search(line)
    amount_match = rx(r"([\d,]+\.\d{2})\s*(Dr|Cr)\b", I).search(line)
    row = None
    if date_match and amount_match:
        direction = "credit" if amount_match[2].lower() == "cr" else "debit"
        row = _row(line, date_match, amount_match, direction)
    return row or _bank_line(line)


def _read_lines(text, line_filter, reader, trim=False) -> list:
    seen = set()
    rows = []
    for line in split_lines(text):
        line = line.strip() if trim else line
        row = reader(line) if line_filter.search(line) else None
        if not row:
            continue
        key = (row["bookedAt"], row["amount"], row["direction"], row.get("payee"))
        if key not in seen:
            seen.add(key)
            rows.append(
                {**row, "bank": "legacy", "parserVersion": PARSER_VERSION, "confidence": "heuristic"}
            )
    return rows


_SLASH_DATE = r"\d{1,2}\/\d{1,2}\/\d{2,4}"
_LEGACY = [
    ("hdfc", rx(r"hdfc", I), rx(rf"hdfc|upi|neft|imps|{_SLASH_DATE}", I), _bank_line),
    ("icici", rx(r"icici", I), rx(r"icici|upi|debited|credited", I), _bank_line),
    (
        "sbi",
        rx(r"state bank|\bsbi\b|yono|sbiin", I),
        rx(r"sbi|yono|neft|imps|upi|withdrawal|deposit|\d{2}-\d{2}-\d{4}", I),
        _sbi_line,
    ),
    (
        "axis",
        rx(r"axis bank|\baxis\b", I),
        rx(rf"axis|upi|neft|imps|debited|credited|{_SLASH_DATE}", I),
        _bank_line,
    ),
    # Node also runs its generic parser here before the fallback; the result is labelled 'generic'
    # either way, but with 3+ rows the summary bank is 'legacy'.
    ("generic", rx(r""), rx(r"^\s*\S.{8,}\S\s*$"), lambda line: _bank_line(line.strip())),
]

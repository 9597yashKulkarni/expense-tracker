"""Dates, amounts, directions and spreadsheet tables -> import rows.

An import row is a dict with bookedAt, amount, direction and optionally payee, note, rawText, bank,
parserVersion, prevBalance, balance, confidence. Absent text is a missing key, not None.
"""

import json
import math
import re
from datetime import date, datetime, timedelta

from ..jscompat import cents, num_str
from ..jsre import I, S, parse_float, rx, squash

MONTHS = {
    m: f"{i:02d}"
    for i, m in enumerate(
        "jan feb mar apr may jun jul aug sep oct nov dec".split(), start=1
    )
}


def is_number(v) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _century(yy: str) -> str:
    return f"19{yy}" if int(yy) > 50 else f"20{yy}"


def normalize_date(raw):
    """'YYYY-MM-DD', or None when the text is no real calendar date."""
    day = _read_date(raw)
    try:
        return day and date.fromisoformat(day).isoformat()
    except ValueError:
        return None


def _read_date(raw):
    if raw is None or raw == "":
        return None
    if isinstance(raw, datetime):
        # Spreadsheet serials can land a moment before midnight; nudge so the intended day is kept.
        return (raw + timedelta(minutes=1)).date().isoformat()
    if isinstance(raw, date):
        return raw.isoformat()
    if is_number(raw):
        if 20000 < raw < 80000:
            moment = datetime(1899, 12, 30) + timedelta(milliseconds=round(raw * 86400000))
            return moment.date().isoformat()
        return None
    s = str(raw).strip()
    m = rx(
        r"^(\d{4}-\d{2}-\d{2})(?:[T ]\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?$"
    ).search(s)
    if m:
        return m[1]
    m = rx(r"^(\d{1,2})[\s/-]*([A-Za-z]{3})[A-Za-z]*[\s/,-]*(\d{2,4})$").search(s)
    if m and m[2].lower() in MONTHS:
        year = _century(m[3]) if len(m[3]) == 2 else m[3]
        return f"{year}-{MONTHS[m[2].lower()]}-{m[1].zfill(2)}"
    m = rx(r"^([A-Za-z]{3})[A-Za-z]*\s+(\d{1,2}),?\s+(\d{4})$").search(s)
    if m and m[1].lower() in MONTHS:
        return f"{m[3]}-{MONTHS[m[1].lower()]}-{m[2].zfill(2)}"
    parts = re.split(r"[/.-]", s)
    if len(parts) == 3 and all(rx(r"^\d+$").search(p) for p in parts):
        a, b, c = parts
        if len(a) == 4:
            return f"{a}-{b.zfill(2)}-{c.zfill(2)}"
        if len(c) == 4:
            return f"{c}-{b.zfill(2)}-{a.zfill(2)}"
        if len(c) == 2:
            return f"{_century(c)}-{b.zfill(2)}-{a.zfill(2)}"
    return None


# PostgreSQL NUMERIC(14,2) upper bound: the only limit applied to amounts.
MAX_IMPORT_TXN_INR = 999_999_999_999.99


def is_plausible_amount(amount) -> bool:
    return is_number(amount) and math.isfinite(amount) and 0 < amount <= MAX_IMPORT_TXN_INR


def _text(raw) -> str:
    return num_str(raw) if is_number(raw) else str(raw)


def parse_amount(raw):
    if raw is None:
        return None
    s = rx(r"[^\d.-]").sub("", _text(raw))
    n = parse_float(s)
    return n if n is not None and math.isfinite(n) and n > 0 else None


def direction_from_text(text, amount_raw="") -> str:
    t = (text or "").lower()
    if rx(r"\bcr\b|credit|credited|received|deposited").search(t):
        return "credit"
    if rx(r"\bdr\b|debit|debited|spent|paid|purchase").search(t):
        return "debit"
    raw = "" if amount_raw is None else _text(amount_raw)
    if "-" in raw:
        return "debit"
    if "+" in raw:
        return "credit"
    return "debit"


def _compact(h) -> str:
    return re.sub(r"[^a-z0-9]", "", "" if h is None else _text(h).lower())


_DIRECTION_HEADER = rx(
    r"^(drcr|crdr|dbcr|crdb|type|txntype|transactiontype|direction|debitcredit|creditdebit|debitcreditindicator)$"
)
_WITHDRAWAL_HEADER = rx(
    r"^(debit|debits|dr|debitamount|debitamt|paidout|moneyout|withdrawals)$"
)
_DEPOSIT_HEADER = rx(r"^(credit|credits|cr|creditamount|creditamt|paidin|moneyin)$")
_PAYEE_HEADER = rx(
    r"(narration|particulars|description|details|transactionremarks|payee|merchant|transactiondetails)"
)


def classify_header(h):
    """Column role of a header cell, covering the names Indian bank exports use. Order matters."""
    c = _compact(h)
    if not c:
        return None
    if _DIRECTION_HEADER.search(c):
        return "direction"
    if "value" in c and ("date" in c or c.endswith("dt")):
        return "valueDate"
    if "balance" in c or c == "bal":
        return "balance"
    if "withdrawal" in c and "deposit" in c:
        return "combined"
    if "debit" in c and "credit" in c:
        return "combined"
    if "date" in c or c in ("dt", "trandt", "txndt"):
        return "date"
    if "withdrawal" in c or _WITHDRAWAL_HEADER.search(c) or c.startswith("debit"):
        return "withdrawal"
    if "deposit" in c or _DEPOSIT_HEADER.search(c) or c.startswith("credit"):
        return "deposit"
    if "amount" in c or "amt" in c:
        return "amount"
    if _PAYEE_HEADER.search(c):
        return "payee"
    if "remark" in c or "note" in c:
        return "note"
    if any(k in c for k in ("chq", "cheque", "refno", "reference", "utr")):
        return "ref"
    return None


def _map_header_row(cells) -> dict:
    out = {}
    for i, cell in enumerate(cells):
        role = classify_header(cell)
        if role and role not in out:
            out[role] = i
    return out


def _header_usable(m) -> bool:
    return "date" in m and any(k in m for k in ("amount", "withdrawal", "deposit", "combined"))


def parse_amount_cell(raw):
    """(value, marker) from a cell such as "1,500.00", "1,500.00(Dr)", "-500" or 1500."""
    if raw is None or raw == "":
        return None, None
    if is_number(raw):
        value = abs(raw) if math.isfinite(raw) and raw != 0 else None
        return value, "debit" if raw < 0 else None
    s = str(raw).strip()
    marker = None
    if rx(r"\bcr\b|\(cr\)|cr\.?$", I).search(s):
        marker = "credit"
    elif rx(r"\bdr\b|\(dr\)|dr\.?$", I).search(s):
        marker = "debit"
    signed = rx(r"^\(?-").search(s) or re.sub(r"[₹\s]", "", s).startswith("-")
    return parse_amount(s), marker or ("debit" if signed else None)


def _parse_balance_cell(raw):
    if raw is None or raw == "":
        return None
    if is_number(raw):
        return raw if math.isfinite(raw) else None
    s = str(raw).strip()
    cleaned = re.sub(r"[,₹\s]", "", s)
    cleaned = rx(r"\(?(cr|dr)\)?\.?$", I).sub("", cleaned)
    n = parse_float(rx(r"[^\d.-]").sub("", cleaned))
    if n is None:
        return None
    return -abs(n) if rx(r"\bdr\b|\(dr\)|dr\.?$", I).search(s) else n


def _stored_cell(v) -> str:
    if v is None:
        return ""
    if isinstance(v, (date, datetime)):
        return normalize_date(v) or ""
    if isinstance(v, bool):
        return "true" if v else "false"
    return _text(v)[:200]


def _cell(row, idx):
    return row[idx] if idx is not None and idx < len(row) else None


def unread_row(position, raw_text, booked_at, prev=None, balance=None) -> dict:
    """A table row left out of the import, kept so the user can complete it. `position` is the number
    of readable rows before it."""
    same = prev is not None and balance is not None and cents(prev) == cents(balance)
    return {
        "position": position,
        "rawText": str(raw_text)[:1500],
        "bookedAt": booked_at,
        "prevBalance": prev,
        "balance": balance,
        "reason": "The balance did not change, so no amount could be confirmed"
        if same
        else "The amount could not be read",
    }


def is_title_row(cells) -> bool:
    """Three or more filled cells without a digit: column titles, whatever the language."""
    filled = [str(c) for c in cells if c not in (None, "")]
    return len(filled) >= 3 and not any(ch.isdigit() for c in filled for ch in c)


def find_header(data):
    """(index of the header row, {role: column}), or (-1, {})."""
    for r, cells in enumerate(data[:40]):
        m = _map_header_row(cells)
        if _header_usable(m):
            return r, m
    return -1, {}


# Header names stored with rows whose columns the user matched, so the re-check can read them again.
_ROLE_TITLES = {
    "date": "Date", "payee": "Narration", "withdrawal": "Debit", "deposit": "Credit",
    "amount": "Amount", "balance": "Balance", "direction": "Type",
}  # fmt: skip
_OPENING_TEXT = rx(r"opening\s*bal|brought\s*forward|carried\s*forward|closing\s*bal|\bb\/?f\b", I)


def read_table(data, columns=None):
    """(rows, unread rows) of a sheet. `columns` ({role: index}) comes from the user; otherwise the
    header decides, and without one the columns are assumed to be date, amount, payee."""
    header_idx = -1
    if columns:
        header_cells = [""] * (max(columns.values()) + 1)
        for role, i in columns.items():
            header_cells[i] = _ROLE_TITLES[role]
    else:
        header_idx, columns = find_header(data)
        header_cells = [_stored_cell(c) for c in data[header_idx]] if columns else []
        columns = columns or {"date": 0, "amount": 1, "payee": 2}

    body = data[header_idx + 1 :]
    rows, unread = _read_rows(body, columns, header_cells)
    if rows and rows[0]["bookedAt"] > rows[-1]["bookedAt"]:
        # Newest first: the running balance only makes sense from the oldest row onwards.
        rows, unread = _read_rows(body[::-1], columns, header_cells)
    return rows, unread


def _read_rows(body, columns, header_cells):
    rows, unread = [], []
    prev = None
    for cells in body:
        row, balance = row_from_cells(cells, columns, prev, header_cells)
        if row:
            rows.append(row)
        elif header_cells and not _OPENING_TEXT.search(" ".join(_stored_cell(c) for c in cells)):
            day = normalize_date(_cell(cells, columns["date"]))
            has_amount = any(
                parse_amount_cell(_cell(cells, columns.get(k)))[0]
                for k in ("withdrawal", "deposit", "combined", "amount")
            )
            undated = has_amount and rx(r"\d").search(_stored_cell(_cell(cells, columns["date"])))
            if day or undated:
                text = " | ".join(t for t in map(_stored_cell, cells) if t)
                item = unread_row(len(rows), text, day, prev, balance)
                if undated:
                    item["reason"] = "The date could not be read"
                unread.append(item)
        if balance is not None:
            prev = balance
    return rows, unread


def rows_from_table(data) -> list:
    return read_table(data)[0]


def row_from_cells(row, columns, prev, header_cells=()):
    """(import row or None, running balance or None). The balance movement validates or supplies the amount."""
    balance = _parse_balance_cell(_cell(row, columns.get("balance")))
    booked_at = normalize_date(_cell(row, columns.get("date")))
    if not booked_at:
        return None, balance

    payee_raw = _cell(row, columns.get("payee"))
    note_raw = _cell(row, columns.get("note"))
    dir_raw = _cell(row, columns.get("direction"))
    dir_text = "" if dir_raw is None else _text(dir_raw).strip()
    if payee_raw is not None and payee_raw != "":
        payee_text = _text(payee_raw)
    else:
        payee_text = "" if note_raw is None else _text(note_raw)

    amount = direction = amt_raw = None
    explicit = False
    w = parse_amount_cell(_cell(row, columns.get("withdrawal")))[0]
    d = parse_amount_cell(_cell(row, columns.get("deposit")))[0]
    if w or d:
        amount = max(w or 0, d or 0)
        direction = "credit" if (d or 0) >= (w or 0) else "debit"
        explicit = True
    else:
        idx = columns.get("combined", columns.get("amount"))
        if idx is not None:
            amt_raw = _cell(row, idx)
            amount, marker = parse_amount_cell(amt_raw)
            direction = direction_from_text(dir_text) if dir_text else marker
            explicit = direction is not None

    chained = False
    if prev is not None and balance is not None and cents(balance) != cents(prev):
        move = abs(cents(balance) - cents(prev))
        if not amount or cents(amount) == move:
            amount = amount or move / 100
            direction = "credit" if cents(balance) > cents(prev) else "debit"
            chained = True

    if not amount:
        return None, balance
    if not direction:
        direction = direction_from_text(f"{dir_text} {payee_text}", amt_raw)

    raw = json.dumps(
        {"h": list(header_cells), "r": [_stored_cell(c) for c in row]},
        ensure_ascii=False,
        separators=(",", ":"),
    )
    out = {"bookedAt": booked_at, "amount": amount, "direction": direction}
    if payee_text:
        out["payee"] = squash(payee_text)[:200]
    if payee_raw and note_raw:
        out["note"] = _text(note_raw)[:500]
    out.update(
        rawText=f"@xl {raw}"[:1800],
        prevBalance=prev,
        balance=balance,
        confidence="chain" if chained else "explicit" if explicit else "heuristic",
    )
    return out, balance


def rederive_from_table_raw(raw_text, prev_balance=None) -> dict:
    """Read a spreadsheet row again from the "@xl {h, r}" text stored at import time."""
    m = rx(r"^@xl (\{.*\})\s*$", S).search(str(raw_text or ""))
    if not m:
        return {"ok": False, "reason": "not_spreadsheet_raw"}
    try:
        stored = json.loads(m[1])
    except ValueError:
        return {"ok": False, "reason": "raw_text_truncated"}
    header = stored.get("h") or []
    columns = _map_header_row(header)
    if not _header_usable(columns):
        return {"ok": False, "reason": "no_header"}
    row, _ = row_from_cells(stored.get("r") or [], columns, prev_balance, header)
    if not row:
        return {"ok": False, "reason": "unreadable"}
    keys = ("amount", "direction", "payee", "bookedAt", "balance", "confidence")
    return {"ok": True, **{k: row.get(k) for k in keys}}

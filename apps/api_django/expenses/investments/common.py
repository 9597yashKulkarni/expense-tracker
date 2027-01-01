"""Shared helpers for CAS and broker files: numbers, dates, names and holding identity."""

import math
import sys
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

from ..jscompat import js_round
from ..jsre import I, parse_float, rx, squash

_MONTHS = {m: f"{i:02d}" for i, m in enumerate("jan feb mar apr may jun jul aug sep oct nov dec".split(), 1)}
_IST = timezone(timedelta(hours=5, minutes=30))


@dataclass
class ParsedHolding:
    name: str
    isin: str | None
    holding_type: str  # mutual_fund | stock | etf | bond | other
    quantity: float
    unit_price: float | None
    price_as_of: str | None
    cost_value: float | None
    market_value: float | None
    broker: str | None
    folio: str | None
    section: str  # 'mf' | 'demat': decides the default account
    import_key: str
    symbol: str | None = None


def ist_today() -> str:
    return datetime.now(_IST).date().isoformat()


def is_isin(value) -> bool:
    return isinstance(value, str) and rx(r"^IN[A-Z0-9]{9}\d$").search(value.strip().upper()) is not None


def parse_number(raw):
    """"1,23,456.70", "Rs. 450", "(1,200.50)" (negative); None when the cell is not a number."""
    if raw is None or isinstance(raw, bool):
        return None
    if isinstance(raw, (int, float)):
        return raw if math.isfinite(raw) else None
    s = str(raw).strip()
    if not s or rx(r"^(-+|n\/?a|nil|--)$", I).search(s):
        return None
    negative = s.startswith("(") and s.endswith(")")
    if negative:
        s = s[1:-1]
    s = rx(r"[,\s]").sub("", rx(r"(?:rs\.?|inr|₹)", I).sub("", s))
    if s.startswith("-"):
        negative = not negative
        s = s[1:]
    if not rx(r"^(?:\d*\.?\d+|\d+\.)$").search(s):
        return None
    n = parse_float(s)
    return -n if negative else n


def parse_date(raw):
    """"31-Dec-2023", "31/12/2023" or "2023-12-31" -> "2023-12-31", else None."""
    s = str(raw or "").strip()
    m = rx(r"^(\d{4})-(\d{2})-(\d{2})").search(s)
    if m:
        return m[0]
    m = rx(r"^(\d{1,2})[-\s/]([A-Za-z]{3})[A-Za-z]*[-\s/,]*(\d{4})$").search(s)
    if m and m[2].lower() in _MONTHS:
        return f"{m[3]}-{_MONTHS[m[2].lower()]}-{m[1].zfill(2)}"
    m = rx(r"^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$").search(s)
    return f"{m[3]}-{m[2].zfill(2)}-{m[1].zfill(2)}" if m else None


def normalize_name(name) -> str:
    s = str(name or "").lower().replace("&", " and ")
    s = rx(r"\([^)]*\)").sub(" ", s)
    s = rx(r"[^a-z0-9]+").sub(" ", s)
    return squash(rx(r"\b(?:the|option|plan)\b").sub(" ", s))


def import_key_for(holding_type, isin, name, folio=None, symbol=None) -> str:
    """Identity of a holding, so importing the same file twice updates rather than duplicates."""
    f = rx(r"\s+").sub("", str(folio or "")).upper()
    if holding_type == "mutual_fund" and f:
        return f"{isin}|{f}" if isin else f"name:{normalize_name(name)}|{f}"
    if isin:
        return isin
    if symbol:
        return f"sym:{symbol.strip().upper()}"
    return f"name:{normalize_name(name)}"


def infer_holding_type(isin, name) -> str:
    n = str(name or "").upper()
    code = str(isin or "").upper()
    if rx(r"\bETF\b|BEES|EXCHANGE TRADED").search(n):
        return "etf"
    if rx(r"\bSGB\b|GOLD BOND|\bNCD\b|DEBENTURE|\bBOND\b|G-?SEC|GOVT|GOVERNMENT SEC").search(n):
        return "bond"
    if code.startswith("INF"):
        return "mutual_fund"
    if code.startswith("IN0"):
        return "bond"
    return "stock" if code.startswith("INE") else "other"


def effective_holding_type(row) -> str:
    """Stored type, else a guess from the ISIN (rows typed in before types existed)."""
    if row["holding_type"]:
        return row["holding_type"]
    code = row["isin"] or (row["symbol_or_isin"] if is_isin(row["symbol_or_isin"]) else None)
    return infer_holding_type(code, row["name"]) if code else "other"


def round_to(n: float, places: int = 2) -> float:
    factor = 10**places
    return js_round((n + sys.float_info.epsilon) * factor) / factor

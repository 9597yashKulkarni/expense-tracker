"""Bank alert emails. New emails are no longer ingested; this re-reads rows stored earlier."""

from datetime import datetime, timezone

from ..jsre import I, rx, split_lines
from .row_utils import direction_from_text, normalize_date, parse_amount


def _today() -> str:
    return datetime.now(timezone.utc).date().isoformat()


def _booked_at(match):
    return normalize_date(match[1]) if match else _today()


def parse_email_alerts(text: str) -> list:
    rows = []
    single = _single_alert(text)
    if single:
        rows.append(single)
    for line in split_lines(text):
        row = _alert_line(line) if len(line) >= 12 else None
        if row and all(r["rawText"] != row["rawText"] for r in rows):
            rows.append(row)
    return rows[:20]


def _single_alert(body: str):
    m = rx(r"(?:Rs\.?|INR|₹)\s*([\d,]+(?:\.\d{1,2})?)", I).search(body) or rx(
        r"(?:debited|credited|spent|paid)\s*(?:with|for|by)?\s*(?:Rs\.?|INR|₹)?\s*([\d,]+(?:\.\d{1,2})?)", I
    ).search(body)
    amount = parse_amount(m[1]) if m else None
    if not amount:
        return None
    booked_at = _booked_at(
        rx(r"(\d{1,2}[/-]\d{1,2}[/-]\d{2,4})").search(body)
        or rx(r"(\d{4}-\d{2}-\d{2})").search(body)
    )
    if not booked_at:
        return None
    vpa = rx(r"VPA[:\s]+([^\s,]+)", I).search(body) or rx(r"UPI[/-]([A-Za-z0-9._-]+)", I).search(body)
    merchant = rx(r"(?:at|to|from)\s+([A-Z0-9][A-Za-z0-9 .&'-]{2,40})").search(body)
    return {
        "bookedAt": booked_at,
        "amount": amount,
        "direction": direction_from_text(body, m[0]),
        "payee": vpa[1] if vpa else merchant[1].strip() if merchant else None,
        "rawText": body[:4000],
    }


def _alert_line(line: str):
    m = rx(r"(?:Rs\.?|INR|₹)?\s*([\d,]+(?:\.\d{1,2})?)").search(line)
    amount = parse_amount(m[1]) if m else None
    if not amount or amount > 50_000_000:
        return None
    booked_at = _booked_at(rx(r"(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}-\d{2}-\d{2})").search(line))
    if not booked_at:
        return None
    return {
        "bookedAt": booked_at,
        "amount": amount,
        "direction": direction_from_text(line, m[0]),
        "payee": line.replace(m[0], "", 1).strip()[:200] or None,
        "rawText": line[:500],
    }

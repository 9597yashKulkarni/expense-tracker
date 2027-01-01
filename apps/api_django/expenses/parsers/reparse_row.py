"""Read one stored row again from its raw_text with the current parser of its bank."""

from ..jsre import rx
from .balance_chain import balance_candidates_from_chunk, rederive_from_chunk
from .bank_formats import format_by_id
from .email_alert import parse_email_alerts
from .row_utils import rederive_from_table_raw
from .scb import ROW_START, balance_candidates, rederive_chunk


def infer_parser_bank(parser_bank, source, raw_text) -> str:
    """Rows older than the parser_bank column are recognised by the shape of their raw text."""
    if parser_bank:
        return parser_bank
    raw = str(raw_text or "")
    if source == "email":
        return "email"
    if raw.startswith("@xl "):
        return "excel"
    if ROW_START.search(rx(r"\r?\n").sub("", raw)):
        return "scb"
    return "unknown"


def balance_candidates_from_raw(bank, raw_text) -> list:
    if not raw_text:
        return []
    if bank == "scb":
        return balance_candidates(raw_text)
    cfg = format_by_id(bank)
    return balance_candidates_from_chunk(cfg, raw_text) if cfg else []


def rederive_row(bank, source, raw_text, prev_balance=None) -> dict:
    """`trusted` marks results safe to apply unseen: validated against the running balance, read from
    explicit spreadsheet columns, or re-read from an email alert."""
    if not raw_text:
        return {"ok": False, "reason": "no_raw_text"}
    if bank == "email" or source == "email":
        rows = parse_email_alerts(raw_text)
        if not rows:
            return {"ok": False, "reason": "unreadable"}
        # No bookedAt: emails without a date were stamped with the import day, so it is not re-derived.
        found = {k: rows[0][k] for k in ("amount", "direction", "payee")}
        return {"ok": True, "bank": "email", **found, "confidence": "email", "trusted": True}

    if bank == "scb":
        res = rederive_chunk(raw_text, prev_balance)
    elif bank == "excel":
        res = rederive_from_table_raw(raw_text, prev_balance)
    else:
        cfg = format_by_id(bank)
        if not cfg:
            return {"ok": False, "reason": "no_parser_for_row"}
        res = rederive_from_chunk(cfg, raw_text, prev_balance)
    if not res["ok"]:
        return res
    trusted = res["confidence"] == "chain" or (bank == "excel" and res["confidence"] == "explicit")
    return {**res, "bank": bank, "trusted": trusted}

"""Standard Chartered (SCBL) savings statements: Date | Value Date | Description | Cheque | Deposit |
Withdrawal | Balance, with duplicated dates, multi-line narration and amounts glued at the row end."""

from ..jscompat import js_round
from ..jsre import I, rx, split_lines, squash
from .balance_chain import (
    PARSER_VERSION,
    Derived,
    empty_stats,
    resolve_tail,
    suffix_amount_candidates,
)
from .bank_formats import SCB_BRAND, SCB_HEADER
from .row_utils import (
    direction_from_text,
    is_plausible_amount,
    normalize_date,
    parse_amount,
    unread_row,
)

ROW_START = rx(r"^(\d{1,2} [A-Za-z]{3} \d{4})(\d{1,2} [A-Za-z]{3} \d{4})")


def _paise(value: float) -> float:
    return js_round(value * 100) / 100


def pop_balance(s: str):
    """(value, raw text, remaining text) of the rightmost column."""
    for pattern in (r"(\d{1,3}(?:,\d{3})+\.\d{2})$", r"(\d{1,9}\.\d{2})$"):
        m = rx(pattern).search(s)
        val = parse_amount(m[1]) if m else None
        if val:
            return _give_back_paise(val, m[1], s[: len(s) - len(m[1])])
    return None


def _give_back_paise(val, raw, rest):
    """ "50.50" + "9,950.00" is printed "50.509,950.00": the first digits are the amount's paise."""
    m = rx(r"\d\.(\d?)$").search(rest)
    take = 2 - len(m[1]) if m else 0
    if take and rx(rf"^\d{{{take + 1}}}").search(raw):
        return parse_amount(raw[take:]) or val, raw[take:], rest + raw[:take]
    return val, raw, rest


def _amount_candidates(s: str) -> list:
    out = []
    for pattern, kind in (
        (r"SCBL\d{7}(\d{1,2},\d{3}\.\d{2})$", "scb"),
        (r"SCBL\d{7}(\d,\d{3}\.\d{2})$", "scb"),
        (r"(\d,\d{3}\.\d{2})$", "inr"),
        (r"(\d{1,2},\d{3}\.\d{2})$", "inr"),
        (r"(\d{1,3}(?:,\d{3})+\.\d{2})$", "grouped"),
        (r"(\d{1,7}\.\d{2})$", "plain"),
    ):
        m = rx(pattern).search(s)
        val = parse_amount(m[1]) if m else None
        if val and all(raw != m[0] for _, raw, _ in out):
            out.append((val, m[0], kind))
    return out


def _pop_amount(s: str, prev, balance):
    """Narration digits are glued to the amount, so take the candidate closest to the balance movement."""
    cands = _amount_candidates(s)
    if not cands:
        return None
    if prev is not None:
        delta = abs(balance - prev)
        best = min(cands, key=lambda c: abs(c[0] - delta))
        return best if abs(best[0] - delta) <= max(0.05, delta * 0.035) else None
    scb = next((c for c in cands if c[2] == "scb"), None)
    return scb or (cands[0] if len(cands) == 1 else None)


def extract_txn_and_balance(body: str, prev=None):
    """(amount, balance, length of the consumed suffix)."""
    popped = pop_balance(body.strip())
    if not popped:
        return None
    balance, balance_raw, rest = popped
    txn = _pop_amount(rest.strip(), prev, balance)
    return (txn[0], balance, len(txn[1]) + len(balance_raw)) if txn else None


def extract_from_movement(body: str, prev):
    """No candidate fits: with a known previous balance, the movement itself is the amount."""
    popped = pop_balance(body.strip()) if prev is not None else None
    if not popped:
        return None
    delta = _paise(abs(popped[0] - prev))
    return (delta, popped[0], len(popped[1])) if delta > 0 else None


def derive_chunk(chunk: str, prev):
    header = ROW_START.search(chunk)
    booked_at = normalize_date(header[1]) if header else None
    if not booked_at:
        return None
    body = chunk[header.end() :]
    popped = pop_balance(body.strip())
    if rx(r"BALANCE FORWARD", I).search(body):
        return Derived("opening", balance=popped[0] if popped else None)

    extracted = extract_txn_and_balance(body, prev)
    if prev is not None and not (
        extracted and abs(_paise(abs(extracted[1] - prev)) - extracted[0]) < 0.005
    ):
        # Try every way to split the glued digits before settling for an amount that does not fit.
        exact = resolve_tail(body, prev, exact_only=True)
        if exact:
            extracted = exact.amount, exact.balance, len(body.rstrip()) - len(exact.desc)
            body = body.rstrip()
    via_movement = False
    if not extracted:
        extracted = extract_from_movement(body, prev)
        via_movement = extracted is not None
    if not extracted:
        # Never keep a stale balance: the next row's movement would then span two rows.
        return Derived("unreadable", balance=popped[0] if popped else None)
    amount, balance, suffix_len = extracted
    if not is_plausible_amount(amount):
        return Derived("unreadable", balance=balance)

    description = squash(body[: len(body) - suffix_len])
    if prev is not None and balance != prev:
        direction = "credit" if balance > prev else "debit"
    else:
        direction = direction_from_text(description)

    confidence = "column"
    if via_movement:
        confidence = "movement"
    elif prev is not None:
        agrees = abs(_paise(abs(balance - prev)) - amount) < 0.005
        confidence = "chain" if agrees else "printed"

    row = {"bookedAt": booked_at, "amount": amount, "direction": direction}
    payee = shorten_payee(description)
    if payee:
        row["payee"] = payee
    row.update(
        rawText=chunk[:1500],
        bank="scb",
        parserVersion=PARSER_VERSION,
        prevBalance=prev,
        balance=balance,
        confidence=confidence,
    )
    return Derived("row", balance=balance, row=row)


def parse_scb_statement(text: str) -> dict:
    rows, stats, issues = [], empty_stats(), []
    if not SCB_BRAND.search(text) or not SCB_HEADER.search(text):
        return {"rows": rows, "stats": stats, "issues": issues}
    prev = opening = closing = None
    for chunk in _collapse(text):
        res = derive_chunk(chunk, prev)
        if not res:
            continue
        if res.kind == "opening":
            if res.balance is not None:
                prev = res.balance
                opening = res.balance if opening is None else opening
            continue
        before, prev = prev, res.balance
        if res.kind == "unreadable":
            stats["unreadable"] += 1
            header = ROW_START.search(chunk)
            issues.append(
                unread_row(len(rows), chunk, normalize_date(header[1]), before, res.balance)
            )
            continue
        stats[res.row["confidence"]] += 1
        rows.append(res.row)
        closing = res.balance
    return {
        "rows": rows,
        "stats": stats,
        "issues": issues,
        "openingBalance": opening,
        "closingBalance": closing,
    }


def _one_line(raw_text) -> str:
    return rx(r"\r?\n").sub("", str(raw_text)).strip()


def rederive_chunk(raw_text, prev) -> dict:
    res = derive_chunk(_one_line(raw_text), prev)
    if not res:
        return {"ok": False, "reason": "no_row_start"}
    if res.kind != "row":
        return {"ok": False, "reason": "unreadable"}
    keys = ("amount", "direction", "payee", "bookedAt", "balance", "confidence")
    return {"ok": True, **{k: res.row.get(k) for k in keys}}


def balance_candidates(raw_text) -> list:
    chunk = _one_line(raw_text)
    header = ROW_START.search(chunk)
    if not header:
        return []
    cands = suffix_amount_candidates(chunk[header.end() :].strip(), allow_zero=True)
    return list(dict.fromkeys(c.val for c in cands))


_SKIP_LINE = rx(r"^MR YASH|^Date$|^Value$|^DescriptionCheque|^Page  of \d", I)


def _collapse(text: str) -> list:
    chunks = []
    buf = ""
    for raw in split_lines(text):
        line = raw.strip()
        if not line or line == "Balance" or _SKIP_LINE.search(line):
            continue
        if ROW_START.search(line):
            if buf:
                chunks.append(buf)
            buf = line
        elif buf and line.lower() != "depositwithdrawalbalance":
            buf += line
    if buf:
        chunks.append(buf)
    return chunks


def shorten_payee(description: str):
    d = squash(description or "")
    if not d:
        return None

    def find(pattern):
        return rx(pattern, I).search(d)

    m = find(r"^UPI\/\d+\/([^/]+)")
    if m:
        return _tidy(m[1])
    if find(r"ATM WITHDRAWAL"):
        return "ATM withdrawal"
    if find(r"^PURCHASE "):
        m = find(r"^PURCHASE\s+(.+?)\s+PUNE\s+IN") or find(r"^PURCHASE\s+(.+?)\s+PUNE")
        return _tidy(m[1] if m else "Card purchase")
    if find(r"GROWW PAY SERVICES"):
        return "GROWW (auto-debit)"
    if find(r"NACH\s*DR"):
        return "Indian Bank (NACH)" if find(r"INDIAN BANK") else "NACH debit"
    if find(r"^NEFT "):
        m = find(r"NEFT\s+[A-Z0-9]+(.+?)(?:HSBC BANK|BATCHID:|\/ACC\/)")
        return _tidy(m[1]) if m else "NEFT transfer"
    return _tidy((rx(r"^[A-Z0-9]{12,}\s*").sub("", d) or d)[:120])


def _tidy(raw: str):
    """Insert spaces where the PDF glued words (CENTREINDIA -> CENTRE INDIA)."""
    s = rx(r"\s+").sub(" ", raw)
    s = rx(r"([a-z])([A-Z])").sub(r"\1 \2", s)
    s = rx(r"([A-Z]{2,})([A-Z][a-z])").sub(r"\1 \2", s)
    s = rx(r"CENTREINDIA", I).sub("CENTRE INDIA", s, count=1)
    s = rx(r"LTDPUNE", I).sub("LTD PUNE", s, count=1).strip()
    return (f"{s[:77]}…" if len(s) > 80 else s) or None

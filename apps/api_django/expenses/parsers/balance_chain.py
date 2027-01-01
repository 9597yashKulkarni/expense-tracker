"""Shared parser for statement tables ending in [Withdrawal | Deposit] + Balance columns
(HDFC, ICICI, SBI, Axis, Kotak).

PDF text either keeps columns apart or glues them ("1,500.0051,234.12"), so every number at the end
of a row is only a candidate. The running balance decides: |balance - previous| must equal the amount
to the paisa. When no candidate fits, the balance movement itself is the amount.
"""

from dataclasses import dataclass, field

from ..jscompat import cents
from ..jsre import I, rx, split_lines, squash
from .narration import payee_from_narration
from .row_utils import direction_from_text, is_plausible_amount, normalize_date, unread_row

PARSER_VERSION = 2

_AMOUNT = rx(r"^(?:\d{1,3}(?:,\d{2,3})*,\d{3}|\d+)\.\d{2}$")
_DATE_END = rx(r"\d{2}[/-]\d{2}[/-](?:(?:19|20)\d{2}|\d{2})$")
_MONTH_NAMES = "Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec"
DATE_TOKEN = (
    r"(?:\d{2}[/-]\d{2}[/-](?:(?:19|20)\d{2}|\d{2})"
    rf"|\d{{1,2}}[ /-]?(?:{_MONTH_NAMES})[a-z]*[ /,-]*\d{{4}})"
)


@dataclass(frozen=True)
class BankFormat:
    id: str
    label: str
    brand: object
    header_sets: list  # [(tokens, needs_brand)]
    header_tokens: list
    end_line: object = None
    serial: bool = False  # rows start with a serial number (ICICI "S No.")
    junk_tail: object = None  # trailing column to ignore (Axis "Init. Br")
    summary_opening: object = None


@dataclass(frozen=True)
class Candidate:
    val: float
    raw: str
    start: int
    boundary: bool


@dataclass(frozen=True)
class Tail:
    amount: float | None
    balance: float
    direction: str | None
    method: str
    desc: str


@dataclass(frozen=True)
class _Variant:
    base: str
    marker: str | None
    cands: list


@dataclass
class Derived:
    kind: str  # 'opening' | 'row' | 'unreadable'
    balance: float | None = None
    prev_used: float | None = None
    row: dict = field(default_factory=dict)


def empty_stats() -> dict:
    return {"chain": 0, "movement": 0, "printed": 0, "column": 0, "unreadable": 0}


def suffix_amount_candidates(text: str, allow_zero=False) -> list:
    """All suffixes of `text` that read as an amount, cleanly delimited ones first."""
    s = text.rstrip()
    out = []
    for i in range(max(0, len(s) - 26), len(s) - 3):
        if not ("0" <= s[i] <= "9"):
            continue
        raw = s[i:]
        if not _AMOUNT.search(raw) or rx(r"^0\d").search(raw):
            continue
        val = float(raw.replace(",", ""))
        if not allow_zero and val <= 0:
            continue
        boundary = i == 0 or not rx(r"[\d,./]").search(s[i - 1]) or bool(_DATE_END.search(s[:i]))
        out.append(Candidate(val, raw, i, boundary))
    return [c for c in out if c.boundary] + [c for c in out if not c.boundary]


def strip_marker(text: str):
    """ "1,500.00(Dr)" -> ("1,500.00", "debit")."""
    m = rx(r"(?<=\d)\s*\(?\s*(Cr|Dr)\s*\)?\.?\s*$", I).search(text)
    if not m:
        return text.rstrip(), None
    return text[: m.start()].rstrip(), "credit" if m[1].lower() == "cr" else "debit"


def _strip_zero_token(rest: str):
    m = rx(r"(?<![\d.,])0\.00\s*$").search(rest)
    if m:
        return rest[: m.start()].rstrip()
    m = rx(r"(?<=\.\d{2})0\.00\s*$").search(rest) or rx(r"\s-\s*$").search(rest)
    return rest[: m.start()] if m else None


def _amount_variants(rest: str) -> list:
    bases = [rest.rstrip()]
    without_zero = _strip_zero_token(bases[0])
    if without_zero is not None:
        bases.insert(0, without_zero)
    out = []
    for base in bases:
        text, marker = strip_marker(base)
        out.append(_Variant(text, marker, suffix_amount_candidates(text)))
    return out


def _clean_variant(variants):
    return next((v for v in variants if any(c.boundary for c in v.cands)), variants[0])


def resolve_tail(text: str, prev, junk_tail=None, exact_only=False):
    """Read [amount] + balance from the end of `text`, given the balance before this row."""
    t = text.rstrip()
    if junk_tail:
        t = junk_tail.sub("", t)
    body, balance_marker = strip_marker(t)
    balances = suffix_amount_candidates(body, allow_zero=True)
    if not balances:
        return None
    sign = -1 if balance_marker == "debit" else 1
    options = [(b, _amount_variants(body[: b.start])) for b in balances]

    if prev is None:
        b, variants = options[0]
        v = _clean_variant(variants)
        a = next((c for c in v.cands if c.boundary), v.cands[0] if v.cands else None)
        if a is None:
            return Tail(None, b.val * sign, None, "balance-only", v.base)
        return Tail(a.val, b.val * sign, v.marker, "column", v.base[: a.start])

    prev_c = cents(prev)
    for b, variants in options:
        bal_c = cents(b.val * sign)
        delta = abs(bal_c - prev_c)
        if delta == 0:
            continue
        for v in variants:
            hit = next((a for a in v.cands if cents(a.val) == delta), None)
            if hit:
                direction = "credit" if bal_c > prev_c else "debit"
                return Tail(hit.val, b.val * sign, direction, "chain", v.base[: hit.start])
    if exact_only:
        return None

    b, variants = min(
        options, key=lambda o: (not o[0].boundary, abs(cents(o[0].val * sign) - prev_c))
    )
    bal_c = cents(b.val * sign)
    delta = abs(bal_c - prev_c)
    direction = "credit" if bal_c > prev_c else "debit"
    v = _clean_variant(variants)
    if delta == 0:
        return Tail(None, b.val * sign, None, "balance-only", v.base)
    printed = next((c for c in v.cands if c.boundary), None)
    if printed:
        return Tail(
            printed.val, b.val * sign, v.marker or direction, "printed", v.base[: printed.start]
        )
    return Tail(delta / 100, b.val * sign, direction, "movement", v.base)


_CREDIT_HINT = rx(
    r"\b(?:salary|refund|reversal|interest|int\.?\s*pd|cashback|dividend|deposit|received|credited|credit)\b"
    r"|^(?:BY|CR)\b|NEFT\s*CR|\bUPI[-/]?CR\b|\bCR\b",
    I,
)
_OPENING = rx(
    r"^\W*(?:opening\s*bal(?:ance)?|balance\s*(?:b\/?f|brought\s*forward|forward|c\/?f|carried\s*forward)"
    r"|(?:bal\s*)?b\/?f\b|brought\s*forward|balance\s*b\/?d)",
    I,
)
_ENDS_WITH_AMOUNT = rx(r"\d\.\d{2}\s*(?:\(?(?:Cr|Dr)\)?)?\s*$", I)
_PAGE_NOISE = rx(
    r"^(?:page\s*(?:no\.?)?\s*[:.]?\s*\d+|\d+\s*(?:of|\/)\s*\d+$|\*{3,}|-{4,}|_{4,}"
    r"|this is a (?:computer|system)[- ]generated|registered office|customer care|toll free|www\.)",
    I,
)


def _guess_direction(desc: str) -> str:
    return "credit" if _CREDIT_HINT.search(desc or "") else direction_from_text(desc)


def _is_opening(text: str) -> bool:
    return bool(_OPENING.search(text) and _ENDS_WITH_AMOUNT.search(text))


def _last_amount(text: str):
    cands = suffix_amount_candidates(strip_marker(text)[0], allow_zero=True)
    return cands[0].val if cands else None


def is_header_line(line: str, header_tokens) -> bool:
    c = rx(r"[^a-z0-9]").sub("", line.lower())
    if c in header_tokens:
        return True
    return sum(tok in c for tok in header_tokens) >= min(3, len(header_tokens))


def match_row_start(line: str, cfg: BankFormat):
    """(booked date, text after the leading serial/dates), or None when the line starts no row."""
    lead = r"(?:(\d{1,5})\s*)?" if cfg.serial else "()"
    m = rx(rf"^{lead}({DATE_TOKEN})(?:\s*({DATE_TOKEN}))?", I).search(line)
    if not m:
        return None
    # With a serial number the first date is the value date and the second the transaction date.
    preferred = m[3] if cfg.serial and m[1] and m[3] else m[2]
    booked_at = normalize_date(preferred) or normalize_date(m[2])
    return (booked_at, line[m.end() :].strip()) if booked_at else None


def _join(lines) -> str:
    acc = ""
    for line in lines:
        if not acc:
            acc = line
        else:
            acc += line if acc[-1] in "-/" else f" {line}"
    return acc


def chunk_statement_lines(text: str, cfg: BankFormat) -> list:
    """[('row', lines) | ('opening', text)]: dated lines with their continuation lines."""
    items = []
    buf = None
    ignoring = False

    def flush():
        nonlocal buf
        if buf:
            items.append(("row", buf))
        buf = None

    for raw in split_lines(text):
        line = squash(raw)
        if not line:
            continue
        start = match_row_start(line, cfg)
        if start:
            rest = start[1]
            is_value_date_line = (
                buf and rest and not rx(r"[A-Za-z]").search(rest) and _last_amount(_join(buf)) is None
            )
            if is_value_date_line:
                buf.append(line)
                continue
            flush()
            ignoring = False
            if _is_opening(rest):
                items.append(("opening", rest))
            else:
                buf = [line]
            continue
        if (
            is_header_line(line, cfg.header_tokens)
            or _PAGE_NOISE.search(line)
            or (cfg.end_line and cfg.end_line.search(line))
        ):
            flush()
            ignoring = True
            continue
        if not buf and _is_opening(line):
            items.append(("opening", line))
            continue
        if buf and not ignoring:
            buf.append(line)
    flush()
    return items


def _clean_description(desc: str) -> str:
    desc = rx(r"(?<![\d.,])0\.00\s*$").sub("", desc)
    desc = rx(rf"\s*{DATE_TOKEN}\s*$", I).sub("", desc)
    return squash(desc)


def clip_raw_text(lines, limit=1500) -> str:
    s = "\n".join(lines)
    return s if len(s) <= limit else f"{s[:300]} … {s[len(s) - (limit - 304):]}"


def derive_row(cfg: BankFormat, lines, prev):
    """Read one row chunk with the previous running balance (None = unknown)."""
    start = match_row_start(lines[0], cfg)
    if not start:
        return None
    booked_at, rest = start
    body = [x for x in (rest, *lines[1:]) if x]
    if not body:
        return Derived("unreadable", prev_used=prev)

    joined = _join(body)
    if _is_opening(joined):
        value = _last_amount(joined)
        kind = "unreadable" if value is None else "opening"
        return Derived(kind, balance=value, prev_used=prev)

    # Prefer any line break where the amount agrees with the balance; settle for less afterwards.
    found = None
    used = -1
    for exact in (True, False):
        if found or (exact and prev is None):
            continue
        for k in range(len(body) - 1, -1, -1):
            found = resolve_tail(_join(body[: k + 1]), prev, cfg.junk_tail, exact_only=exact)
            if found:
                used = k
                break
    if not found:
        return Derived("unreadable", prev_used=prev)
    if found.amount is None or not is_plausible_amount(found.amount):
        return Derived("unreadable", balance=found.balance, prev_used=prev)

    description = _clean_description(f"{found.desc} {_join(body[used + 1:])}".strip())
    row = {
        "bookedAt": booked_at,
        "amount": found.amount,
        "direction": found.direction or _guess_direction(description),
        "payee": payee_from_narration(description),
        "balance": found.balance,
        "confidence": found.method,
    }
    return Derived("row", balance=found.balance, prev_used=prev, row=row)


def parse_chain_text(text: str, cfg: BankFormat) -> dict:
    prev = cfg.summary_opening(text) if cfg.summary_opening else None
    prev_from_summary = prev is not None
    opening = prev
    closing = None
    rows = []
    issues = []
    stats = empty_stats()

    for kind, content in chunk_statement_lines(text, cfg):
        if kind == "opening":
            value = _last_amount(content)
            if value is not None:
                prev, prev_from_summary = value, False
                opening = value if opening is None else opening
            continue

        res = derive_row(cfg, content, prev)
        if not res:
            continue
        # An opening balance taken from the summary box may be a misread: do not let it break row one.
        if not rows and prev_from_summary and res.kind == "row" and res.row["confidence"] != "chain":
            res = derive_row(cfg, content, None) or res
        prev_from_summary = False
        prev = res.balance
        if res.kind == "opening":
            opening = res.balance if opening is None else opening
            continue
        if res.kind == "unreadable":
            stats["unreadable"] += 1
            start = match_row_start(content[0], cfg)
            issues.append(
                unread_row(
                    len(rows), clip_raw_text(content), start and start[0], res.prev_used, res.balance
                )
            )
            continue

        row = res.row
        stats[row["confidence"]] += 1
        closing = row["balance"]
        out = {
            "bookedAt": row["bookedAt"],
            "amount": row["amount"],
            "direction": row["direction"],
            "payee": row["payee"],
            "rawText": clip_raw_text(content),
            "bank": cfg.id,
            "parserVersion": PARSER_VERSION,
            "prevBalance": res.prev_used,
            "balance": row["balance"],
            "confidence": row["confidence"],
        }
        if out["payee"] is None:
            del out["payee"]
        rows.append(out)

    return {
        "rows": rows,
        "stats": stats,
        "issues": issues,
        "openingBalance": opening,
        "closingBalance": closing,
    }


def _chunk_lines(raw_text) -> list:
    return [line for line in map(squash, split_lines(str(raw_text))) if line]


def rederive_from_chunk(cfg: BankFormat, raw_text, prev_balance) -> dict:
    lines = _chunk_lines(raw_text)
    if not lines:
        return {"ok": False, "reason": "empty_raw_text"}
    res = derive_row(cfg, lines, prev_balance)
    if not res:
        return {"ok": False, "reason": "no_row_start"}
    if res.kind != "row":
        return {"ok": False, "reason": "unreadable"}
    return {"ok": True, **res.row}


def balance_candidates_from_chunk(cfg: BankFormat, raw_text) -> list:
    """Every reading of the balance at the end of a stored chunk, most likely first. Glued text is
    ambiguous ("1,299.502,96,707.28"), so the next row's chain decides which one is right."""
    lines = _chunk_lines(raw_text)
    start = match_row_start(lines[0], cfg) if lines else None
    if not start:
        return []
    body = [x for x in (start[1], *lines[1:]) if x]
    for k in range(len(body) - 1, -1, -1):
        t = _join(body[: k + 1])
        if cfg.junk_tail:
            t = cfg.junk_tail.sub("", t)
        text, marker = strip_marker(t)
        cands = suffix_amount_candidates(text, allow_zero=True)
        if cands:
            sign = -1 if marker == "debit" else 1
            return list(dict.fromkeys(c.val * sign for c in cands))
    return []

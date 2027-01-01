"""Bank narration -> short payee label (UPI / NEFT / IMPS / ACH / POS / ATM ...)."""

from ..jsre import I, rx, squash

_IFSC = rx(r"^[A-Z]{4}0[A-Z0-9]{6}$", I)
_VPA = rx(r"^[A-Za-z0-9._-]{2,}@[A-Za-z0-9.-]{2,}$")
_NOTE_WORDS = rx(
    r"^(payment|pay|paid|sent|send|transfer|collect|mandate|refund|upi|na|n\/a|nil|dr|cr|p2a|p2m|p2p|p2b"
    r"|imps|neft|rtgs|mb|ib|ref|reference|from|to)\b",
    I,
)
_BANK_WORDS = rx(r"\b(bank|bnk|ltd|limited)\b", I)
_KEYWORD = rx(
    r"(?:UPI[-/]|NEFT[\s-]|IMPS[-/]|RTGS|ACH |NACH|POS |ATM[- ]|MMT\/|BIL\/)", I
)


def _is_ref(token: str) -> bool:
    t = rx(r"\s+").sub("", token)
    return bool(
        rx(r"^[A-Z]{0,6}\d{6,}$", I).search(t)
        or rx(r"^[X*]{2,}\d{2,}$", I).search(t)
        or rx(r"^\d{6}X+\d{4}$", I).search(t)
    )


def _tidy(raw, limit=80):
    if not raw:
        return None
    s = rx(r"([a-z])([A-Z])").sub(r"\1 \2", rx(r"\s+").sub(" ", raw)).strip()
    if len(s) > limit:
        s = f"{s[: limit - 1]}…"
    return s or None


def _fields(d: str) -> list:
    parts = rx(r"[/*]|(?<=\S)-(?=\S)|\s-\s").split(d)
    return [p.strip() for p in parts if p.strip()]


def _pick_name(tokens):
    for t in tokens:
        if (
            not _IFSC.search(t)
            and not _is_ref(t)
            and not _VPA.search(t)
            and not _NOTE_WORDS.search(t)
            and not _BANK_WORDS.search(t)
            and rx(r"[A-Za-z]{2}").search(t)
        ):
            return t
    vpa = next((t for t in tokens if _VPA.search(t)), None)
    return vpa.split("@")[0] if vpa else None


def payee_from_narration(description):
    d = squash(description or "")
    if not d:
        return None
    d = rx(r"^(?:TO|BY)\s+TRANSFER\s*[-:]?\s*", I).sub("", d).strip()

    # A cheque / reference column can be glued in front ("000030UPI-...", "ICICN2NEFT CR-...").
    kw = _KEYWORD.search(d)
    if kw and 0 < kw.start() <= 14 and rx(r"^[A-Z0-9]+$", I).search(d[: kw.start()]):
        d = d[kw.start() :]

    def has(pattern):
        return rx(pattern, I).search(d)

    if has(r"\b(?:ATM|NFS|CASH\s*WD?L|CASH WITHDRAWAL)\b") and not has(r"^UPI"):
        return "ATM withdrawal"
    if has(r"\bINT\.?\s*(?:PD|PAID|CREDIT)|INTEREST\s*(?:PAID|CREDIT|CR)|\bINT\.?CR\b"):
        return "Interest credit"
    if has(r"^UPI\b"):
        return _tidy(_pick_name(_fields(d)[1:]) or "UPI payment")
    if has(r"^(?:MMT\/)?IMPS\b") or has(r"^MMT\/"):
        good = [
            t
            for t in _fields(d)
            if not rx(r"^(?:MMT|IMPS)$", I).search(t)
            and not _is_ref(t)
            and not _IFSC.search(t)
            and not _BANK_WORDS.search(t)
        ]
        name = good[1] if has(r"^MMT\/") and len(good) > 1 else (good[0] if good else None)
        return _tidy(name or "IMPS transfer")
    if has(r"^(?:NEFT|RTGS)\b"):
        fallback = "RTGS transfer" if has(r"^RTGS") else "NEFT transfer"
        return _tidy(_pick_name(_fields(d)[1:]) or fallback)
    if has(r"^ACH\b|^NACH\b|\bECS\b"):
        rest = rx(r"^N?ACH\s*[DC]?\s*[-/]?\s*", I).sub("", d)
        return _tidy(_pick_name(_fields(rest)) or "Auto-debit (ACH)")
    if has(r"^POS\b"):
        m = rx(r"^POS\s*", I).sub("", d)
        m = rx(r"^\d{6}X+\d{4}\s*", I).sub("", m)
        m = rx(r"^[X\d]{10,}\s*", I).sub("", m)
        return _tidy(_pick_name(_fields(m)) or m or "Card purchase")
    if has(r"^(?:BIL|BILLPAY|BILL)\b"):
        return _tidy(_pick_name(_fields(d)[1:]) or "Bill payment")
    if has(r"^(?:CHQ|CHEQUE|CLG|CLEARING)\b"):
        return "Cheque"
    cleaned = rx(r"^[A-Z0-9]{12,}[-\s]*", I).sub("", d)
    cleaned = rx(r"\s*[A-Z]{0,4}\d{9,}\s*$", I).sub("", cleaned).strip()
    return _tidy(cleaned or d)

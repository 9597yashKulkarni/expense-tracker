"""Bank narration -> stable lowercase merchant key ("UPI/4123/SWIGGY/x@icici" -> "swiggy")."""

import re

from ..jsre import rx, squash
from .merchant_words import CHANNEL_PREFIX, COMPANY_SUFFIX, NOISE_SEGMENT, PLACES, TITLES

A = re.ASCII

_IFSC = rx(r"^[a-z]{4}0[a-z0-9]{6}$")
_VPA = rx(r"\S+@\S+")
_DATES = [
    rx(r"\b\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}\b", A),
    rx(r"\b\d{1,2}\s?[a-z]{3}\s?\d{2,4}\b", A),
    rx(r"\b\d{4}-\d{2}-\d{2}\b", A),
]
_MASKED = rx(r"\b\d{0,6}[x*]{2,}\d{2,6}\b", A)
_ALNUM_WORD = rx(r"\b[a-z]*\d[a-z0-9]*\b", A)
_SHORT_NUMBER = rx(r"^\d{1,4}$")
_TWO_LETTERS = rx(r"[a-z]{2}")
_SEGMENT_SPLIT = rx(r"\/|\*|(?<=\S)-(?=\S)|\s-\s|\|")
_INTEREST = rx(
    r"^(?:\d+\s*)?(?:int\.?\s*pd|int\.?\s*paid|interest|int\.?\s*cr|int\.?\s*credit|credit interest|savings interest|sb int)"
)
_ATM = rx(r"^(?:atm|nfs|eaw|cash\s*(?:wdl|withdrawal|withdrawl)|self\s+cash)")
_ACRONYMS = frozenset("lic hdfc icici sbi irctc dmart upi atm kfc bsnl mtnl act emi ola".split())


def _is_ref_segment(seg: str) -> bool:
    t = rx(r"\s+").sub("", seg)
    return bool(
        rx(r"^\d{5,}$").search(t)
        or (rx(r"\d").search(t) and len(t) >= 8 and rx(r"^[a-z0-9]+$").search(t))
        or _IFSC.search(t)
        or rx(r"^[x*]{2,}\d+$").search(t)
    )


def _clean(s: str) -> str:
    t = _VPA.sub(" ", s.lower().replace("_", " "))
    for date in _DATES:
        t = date.sub(" ", t)
    t = _MASKED.sub(" ", t)
    t = _ALNUM_WORD.sub(
        lambda m: " " if len(m[0]) >= 5 and rx(r"\d{3,}").search(m[0]) else m[0], t
    )
    t = rx(r"\d{5,}").sub(" ", t)
    t = rx(r"['’.]").sub("", t)
    t = rx(r"[^a-z0-9&]+").sub(" ", t).replace("&", " and ")
    return squash(t)


def _trim(tokens: list) -> list:
    t = list(tokens)
    while len(t) > 1 and (
        t[0] in CHANNEL_PREFIX or t[0] in NOISE_SEGMENT or t[0] in TITLES or _SHORT_NUMBER.search(t[0])
    ):
        t.pop(0)
    while (
        len(t) > 1
        and t[-2] != "of"
        and (
            _SHORT_NUMBER.search(t[-1])
            or t[-1] in PLACES
            or t[-1] in COMPANY_SUFFIX
            or t[-1] in NOISE_SEGMENT
        )
    ):
        t.pop()
    return t


def _from_segments(text: str):
    for seg in filter(None, (s.strip() for s in _SEGMENT_SPLIT.split(text))):
        low = rx(r"\s+").sub(" ", seg.lower())
        if low in NOISE_SEGMENT or low in CHANNEL_PREFIX:
            continue
        if "@" in low and " " not in low:
            continue
        if _is_ref_segment(low):
            continue
        cleaned = _clean(seg)
        if not _TWO_LETTERS.search(cleaned):
            continue
        tokens = _trim(cleaned.split(" "))
        if len(tokens) == 1 and (tokens[0] in CHANNEL_PREFIX or tokens[0] in NOISE_SEGMENT):
            continue
        return tokens
    return None


def _key_from(source) -> str:
    raw = squash(str(source or ""))
    if not raw:
        return ""
    low = raw.lower()
    if _INTEREST.search(low):
        return "interest credit"
    if _ATM.search(low):
        return "atm cash withdrawal"
    tokens = None
    first = rx(r"[\s/*-]").split(low)[0]
    if rx(r"[/*]").search(raw) or (first in CHANNEL_PREFIX and rx(r"\S-\S").search(raw)):
        tokens = _from_segments(raw)
    if tokens is None:
        cleaned = _clean(raw)
        if not cleaned:
            return ""
        tokens = _trim(cleaned.split(" "))
    tokens = [t for t in tokens if t and not rx(r"^\d{5,}$").search(t)]
    key = " ".join(tokens[:3]).strip()
    return key if _TWO_LETTERS.search(key) else ""


def merchant_key(payee, raw_text) -> str:
    """'' when nothing usable is left."""
    key = _key_from(payee)
    return key if key and key != "upi" else _key_from(raw_text)


def merchant_label(key, fallback=None) -> str:
    k = str(key or "").strip()
    if not k:
        return (str(fallback).strip()[:60] if fallback else "") or "Unknown"
    return " ".join(w.upper() if w in _ACRONYMS else w[:1].upper() + w[1:] for w in k.split(" "))


def is_usable_key(key) -> bool:
    """False for keys too generic to learn from or to apply to similar rows."""
    return isinstance(key, str) and len(key) >= 3 and rx(r"[a-z]{3}").search(key) is not None

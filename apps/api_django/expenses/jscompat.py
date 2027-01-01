"""JavaScript number semantics that stored data and the API contract depend on.

Dedupe keys created by the Node API hash the amount as JavaScript prints it ("450", "450.5").
Python prints 450.0, which would give every existing transaction a new key, so anything hashed or
serialised goes through these helpers.
"""

import math
from decimal import Decimal


def num(value):
    """Number(value) for database values: Decimal/str -> float, None -> 0."""
    return float(value) if value is not None else 0.0


def opt_num(value):
    return None if value is None else float(value)


def num_str(value) -> str:
    """String(number) for the magnitudes used here (1e-6 <= |x| < 1e21, and 0)."""
    if isinstance(value, bool):
        raise TypeError("num_str expects a number")
    if isinstance(value, int):
        return str(value)
    text = format(Decimal(repr(float(value))), "f")
    if "." in text:
        text = text.rstrip("0").rstrip(".")
    return "0" if text in ("-0", "") else text


def js_round(value: float) -> int:
    """Math.round: halves go up (Python's round() sends halves to the even neighbour)."""
    return math.floor(value + 0.5)


def cents(value) -> int:
    return js_round(float(value) * 100)


def plain_number(value: float):
    """Integral floats become ints so JSON shows 450 rather than 450.0, as JSON.stringify does."""
    if not math.isfinite(value):
        return None
    return int(value) if value.is_integer() and abs(value) < 2**53 else value

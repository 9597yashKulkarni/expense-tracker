"""Compile regular expressions with JavaScript meaning.

In Python `\\d` also matches non-ASCII digits and `$` also matches before a trailing newline. Both
matter when reading amounts from the end of statement lines, so they are rewritten here.
"""

import re
from functools import lru_cache

I = re.IGNORECASE
S = re.DOTALL


@lru_cache(maxsize=None)
def rx(pattern: str, flags: int = 0) -> re.Pattern:
    out = []
    in_class = False
    i = 0
    while i < len(pattern):
        ch = pattern[i]
        if ch == "\\":
            pair = pattern[i : i + 2]
            if pair == r"\d":
                out.append("0-9" if in_class else "[0-9]")
            else:
                out.append(pair)
            i += 2
            continue
        if ch == "[" and not in_class:
            in_class = True
        elif ch == "[":
            ch = r"\["
        elif ch == "]" and in_class:
            in_class = False
        elif ch == "$" and not in_class:
            ch = r"\Z"
        out.append(ch)
        i += 1
    return re.compile("".join(out), flags)


_SPACES = re.compile(r"\s+")
_FLOAT = re.compile(r"\s*([+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+))")
_NEWLINE = re.compile(r"\r?\n")


def squash(text: str) -> str:
    """Collapse runs of whitespace to one space and trim."""
    return _SPACES.sub(" ", text).strip()


def split_lines(text: str) -> list:
    return _NEWLINE.split(text)


def parse_float(text: str):
    """parseFloat: reads the leading number and ignores the rest; None instead of NaN."""
    m = _FLOAT.match(text)
    return float(m[1]) if m else None

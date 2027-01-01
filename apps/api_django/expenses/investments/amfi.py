"""Mutual-fund NAVs from AMFI's daily file: download, cache for three hours, parse, match."""

import os
import tempfile
import time
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import requests

from ..http import ApiError
from ..jsre import split_lines
from .common import is_isin, ist_today, normalize_name, parse_date, parse_number

AMFI_URL = "https://www.amfiindia.com/spages/NAVAll.txt"
CACHE_SECONDS = 3 * 60 * 60
TIMEOUT_SECONDS = 30


class AmfiUnavailable(ApiError):
    def __init__(self, message):
        super().__init__(502, message, code="AMFI_UNAVAILABLE")


@dataclass(frozen=True)
class Nav:
    code: str
    name: str
    nav: float
    date: str


@dataclass(frozen=True)
class NavIndex:
    by_isin: dict
    by_name: dict
    as_of: str | None
    count: int

    def match(self, isin, name):
        """By ISIN; by normalised scheme name only when the holding has no ISIN."""
        if is_isin(isin):
            return self.by_isin.get(isin.strip().upper())
        return self.by_name.get(normalize_name(name) or None)


def parse_nav_file(text) -> NavIndex:
    """Old layout: code; isin; isin2; name; nav; date. The current one has plan and option before nav."""
    by_isin, by_name, dates = {}, {}, Counter()
    for line in split_lines(str(text or "")):
        parts = [p.strip() for p in line.strip().split(";")]
        if len(parts) < 6 or not (parts[0].isascii() and parts[0].isdigit()):
            continue
        nav, day = parse_number(parts[-2]), parse_date(parts[-1])
        if not nav or nav <= 0 or not day:
            continue
        name = " - ".join([parts[3], *filter(None, parts[4:-2])])
        entry = Nav(parts[0], name, nav, day)
        dates[day] += 1
        for isin in (parts[1].upper(), parts[2].upper()):
            if is_isin(isin):
                by_isin.setdefault(isin, entry)
        if normalize_name(name):
            by_name.setdefault(normalize_name(name), entry)
    # A few schemes publish a day early or late; the most common date is the file's NAV date.
    as_of = max(dates, key=lambda d: (dates[d], d), default=None)
    return NavIndex(by_isin, by_name, as_of, dates.total())


_memory = {}


def clear_cache():
    _memory.clear()


def _download(url) -> str:
    try:
        res = requests.get(
            url,
            timeout=TIMEOUT_SECONDS,
            headers={"User-Agent": "Mozilla/5.0 expense-tracker", "Accept": "text/plain,*/*"},
        )
    except requests.Timeout:
        raise AmfiUnavailable(
            "AMFI did not respond in time - check your internet connection and try again"
        )
    except requests.RequestException:
        raise AmfiUnavailable(
            "Could not reach AMFI (amfiindia.com) - check your internet connection and try again"
        )
    if not res.ok:
        raise AmfiUnavailable(f"AMFI returned HTTP {res.status_code} - try again later")
    text = res.content.decode("utf-8", errors="replace")
    if "scheme code" not in text.lower() or ";" not in text:
        raise AmfiUnavailable("AMFI returned an unexpected response (not the NAV file)")
    return text


def load_nav_text(force=False):
    """(text, from_cache): memory, then today's file on disk, then a download."""
    url = os.environ.get("AMFI_NAV_URL") or AMFI_URL
    if not force and _memory.get("url") == url and time.time() - _memory["at"] < CACHE_SECONDS:
        return _memory["text"], True
    disk = Path(tempfile.gettempdir()) / f"expense-tracker-amfi-navall-{ist_today()}.txt"
    if not force and url == AMFI_URL:
        try:
            saved_at = disk.stat().st_mtime
            if time.time() - saved_at < CACHE_SECONDS:
                text = disk.read_text("utf-8")
                _memory.update(url=url, at=saved_at, text=text)
                return text, True
        except OSError:
            pass  # not downloaded today
    text = _download(url)
    _memory.update(url=url, at=time.time(), text=text)
    if url == AMFI_URL:
        try:
            disk.write_text(text, "utf-8")
        except OSError:
            pass  # the disk copy is only a cache
    return text, False

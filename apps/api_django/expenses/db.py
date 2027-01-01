"""Parameterised SQL with $1, $2 placeholders, supporting both SQLite and PostgreSQL.

Rows come back as dicts in the shape the API returns: uuid -> str, DATE -> 'YYYY-MM-DD',
booleans -> bool, timestamps -> timezone-aware UTC datetime.
Values are always bound as parameters, never formatted into the SQL text.
"""

import re
import threading
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from uuid import UUID

from django.db import IntegrityError, connection

_PLACEHOLDER = re.compile(r"\$(\d+)")
_BOOL_COLUMNS = frozenset(
    {
        "needs_review",
        "is_transfer",
        "is_personal",
        "share_with_household",
        "default_personal",
        "is_system",
        "revoked",
        "pairable",
        "keep",
    }
)
_TIMESTAMP_COLUMNS = frozenset(
    {"created_at", "updated_at", "joined_at", "expires_at", "used_at", "refreshed_at"}
)
_clock_lock = threading.Lock()
_last_utc = None


def is_sqlite() -> bool:
    return connection.vendor == "sqlite"


def utc_now() -> datetime:
    """Strictly increasing UTC timestamp so rows inserted in one import keep their order."""
    global _last_utc
    now = datetime.now(timezone.utc)
    with _clock_lock:
        if _last_utc is not None and now <= _last_utc:
            now = _last_utc + timedelta(microseconds=1)
        _last_utc = now
    return now


def in_clause(values, params: list) -> str:
    """Append `values` to `params` and return '($k, $k+1, ...)'."""
    items = list(values)
    start = len(params) + 1
    params.extend(items)
    return "(" + ", ".join(f"${i}" for i in range(start, start + len(items))) + ")"


def month_expr(column: str) -> str:
    return f"strftime('%Y-%m', {column})" if is_sqlite() else f"to_char({column}, 'YYYY-MM')"


def next_month_expr(column: str) -> str:
    return f"date({column}, '+1 month')" if is_sqlite() else f"({column} + interval '1 month')"


def days_diff_expr(col: str, param: str) -> str:
    return f"abs(julianday({col}) - julianday({param}))" if is_sqlite() else f"abs({col} - {param}::date)"


def contains_ci_expr(haystack: str, needle: str) -> str:
    if is_sqlite():
        return f"instr(lower({haystack}), lower({needle})) > 0"
    return f"position(lower({needle}) in lower({haystack})) > 0"


def for_update_sql() -> str:
    return "" if is_sqlite() else " FOR UPDATE"


def now_sql() -> str:
    return "CURRENT_TIMESTAMP" if is_sqlite() else "now()"


def distinct_latest_sql(table_alias: str, group_col: str, order_col: str, cols: str, where_sql: str) -> str:
    """One latest row per `group_col` ordered by `order_col DESC` (portable replacement for DISTINCT ON)."""
    return (
        f"SELECT {cols} FROM ("
        f"SELECT {table_alias}.*, ROW_NUMBER() OVER ("
        f"PARTITION BY {table_alias}.{group_col} ORDER BY {table_alias}.{order_col} DESC"
        f") AS _rn FROM {where_sql}"
        f") {table_alias} WHERE {table_alias}._rn = 1"
    )


@dataclass
class Result:
    rows: list
    rowcount: int

    @property
    def first(self):
        return self.rows[0] if self.rows else None


def _parse_timestamp(value):
    if value is None or isinstance(value, datetime):
        return value
    text = str(value).strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    dt = datetime.fromisoformat(text)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _plain(name: str, value, sqlite: bool):
    if value is None:
        return None
    if isinstance(value, UUID):
        return str(value)
    if isinstance(value, date) and not isinstance(value, datetime):
        return value.isoformat()
    if sqlite:
        if name in _BOOL_COLUMNS and isinstance(value, int):
            return bool(value)
        if name in _TIMESTAMP_COLUMNS and isinstance(value, str):
            return _parse_timestamp(value)
    return value


def _bindable(value, sqlite: bool):
    """psycopg refuses a list that mixes ints and floats; SQLite needs flat scalar values."""
    if sqlite:
        if isinstance(value, UUID):
            return str(value)
        if isinstance(value, datetime):
            return value.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S.%f")
        if isinstance(value, date):
            return value.isoformat()
        if isinstance(value, Decimal):
            return float(value)
        if isinstance(value, bool):
            return int(value)
        return value
    if isinstance(value, list) and {type(v) for v in value} >= {int, float}:
        return [float(v) if type(v) is int else v for v in value]
    return value


def query(sql: str, params=()) -> Result:
    sqlite = is_sqlite()
    if sqlite:
        bound = []

        def _replace(match):
            idx = int(match.group(1)) - 1
            bound.append(_bindable(params[idx], True))
            return "%s"

        text = _PLACEHOLDER.sub(_replace, sql.replace("%", "%%"))
    else:
        text = _PLACEHOLDER.sub(r"%(p\1)s", sql.replace("%", "%%"))
        bound = {f"p{i}": _bindable(value, False) for i, value in enumerate(params, start=1)}
    with connection.cursor() as cur:
        cur.execute(text, bound)
        if cur.description is None:
            return Result([], cur.rowcount)
        names = [c[0] for c in cur.description]
        rows = [
            {name: _plain(name, value, sqlite) for name, value in zip(names, row)}
            for row in cur.fetchall()
        ]
        return Result(rows, cur.rowcount)


def sqlstate(exc: BaseException):
    """Database error code ('23505' = unique violation on both PostgreSQL and SQLite)."""
    code = getattr(exc.__cause__, "sqlstate", None)
    if code:
        return code
    if isinstance(exc, IntegrityError) and "UNIQUE constraint failed" in str(exc):
        return UNIQUE_VIOLATION
    return None


UNIQUE_VIOLATION = "23505"

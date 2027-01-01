"""?period=month|year|all with ?month=YYYY-MM / ?year=YYYY, as a half-open date range."""

import re
from dataclasses import dataclass
from datetime import datetime, timezone

from ..http import ApiError

_MONTH = re.compile(r"[0-9]{4}-[0-9]{2}")
_YEAR = re.compile(r"[0-9]{4}")


@dataclass(frozen=True)
class Period:
    kind: str | None = None
    month: str | None = None
    year: str | None = None
    start: str | None = None
    end: str | None = None  # exclusive

    def includes_month(self, month: str) -> bool:
        return (
            self.kind == "all"
            or (self.kind == "year" and month.startswith(self.year))
            or month == self.month
        )


def this_month() -> str:
    return f"{datetime.now(timezone.utc):%Y-%m}"


def resolve_period(q, default_kind="month") -> Period:
    month = q.get("month") if _MONTH.fullmatch(q.get("month") or "") else None
    year = q.get("year") if _YEAR.fullmatch(q.get("year") or "") else None
    kind = q.get("period") if q.get("period") in ("month", "year", "all") else None
    kind = kind or ("month" if month else "year" if year else default_kind)

    if kind == "month":
        month = month or this_month()
        y, m = map(int, month.split("-"))
        if not 1 <= m <= 12:
            raise ApiError(400, "month must be YYYY-MM")
        end = f"{y + 1:04d}-01-01" if m == 12 else f"{y:04d}-{m + 1:02d}-01"
        return Period("month", month, month[:4], f"{month}-01", end)
    if kind == "year":
        year = year or (month[:4] if month else this_month()[:4])
        return Period("year", None, year, f"{year}-01-01", f"{int(year) + 1:04d}-01-01")
    return Period(kind)


def period_clause(period: Period, column: str, params: list) -> str:
    """SQL restricting `column` to the period; appends the bounds to `params`."""
    sql = ""
    if period.start:
        params.append(period.start)
        sql += f" AND {column} >= ${len(params)}"
    if period.end:
        params.append(period.end)
        sql += f" AND {column} < ${len(params)}"
    return sql

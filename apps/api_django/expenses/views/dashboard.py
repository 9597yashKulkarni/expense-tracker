from rest_framework.response import Response
from rest_framework.views import APIView

from ..db import month_expr, next_month_expr, query
from ..fields import is_uuid
from ..jscompat import num
from ..services.balances import latest_account_balances
from ..services.period import Period, period_clause, resolve_period, this_month

_EXPENSE = "COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0)"
_INCOME = "COALESCE(SUM(CASE WHEN t.direction = 'credit' THEN t.amount END), 0)"

_NET_WORTH = """
    WITH latest AS (
      SELECT balance_inr, purpose FROM (
        SELECT bs.balance_inr, fa.purpose,
               ROW_NUMBER() OVER (PARTITION BY bs.account_id ORDER BY bs.as_of_date DESC) AS _rn
        FROM balance_snapshots bs JOIN financial_accounts fa ON fa.id = bs.account_id
        WHERE bs.user_id = $1
      ) x WHERE x._rn = 1
    )
    SELECT COALESCE((SELECT SUM(quantity * unit_price_inr) FROM holdings WHERE user_id = $1), 0)
         + COALESCE((SELECT SUM(balance_inr) FROM latest WHERE purpose <> 'liability'), 0) AS assets,
           COALESCE((SELECT SUM(ABS(balance_inr)) FROM latest WHERE purpose = 'liability'), 0) AS liabilities"""


class _Report:
    """Queries of the dashboard for one user, period and optional account. Transfers never count."""

    def __init__(self, user_id, period: Period, account_id=None):
        self.user_id = user_id
        self.period = period
        self.account_id = account_id

    def _filters(self, params, period=True):
        sql = period_clause(self.period, "t.booked_at", params) if period else ""
        if self.account_id:
            params.append(self.account_id)
            sql += f" AND t.account_id = ${len(params)}"
        return sql

    def totals(self) -> dict:
        params = [self.user_id]
        where = self._filters(params)
        return query(
            f"""SELECT {_EXPENSE} AS expenses, {_INCOME} AS income, COUNT(*) AS n
                FROM transactions t WHERE t.user_id = $1 AND NOT t.is_transfer{where}""",
            params,
        ).first

    def by_category(self, direction, kind) -> list:
        params = [self.user_id, direction, kind]
        where = self._filters(params)
        rows = query(
            f"""SELECT c.id, c.name, c.icon, SUM(t.amount) AS total
                FROM categories c
                JOIN transactions t ON t.category_id = c.id AND t.user_id = c.user_id
                WHERE c.user_id = $1 AND t.direction = $2 AND c.kind = $3 AND NOT t.is_transfer{where}
                GROUP BY c.id, c.name, c.icon
                ORDER BY total DESC""",
            params,
        ).rows
        return [
            {"categoryId": r["id"], "name": r["name"], "icon": r["icon"], "total": num(r["total"])}
            for r in rows
        ]

    def months(self) -> list:
        params = [self.user_id]
        where = self._filters(params, period=False)
        rows = query(
            f"""SELECT {month_expr('t.booked_at')} AS month, COUNT(*) AS count,
                       {_EXPENSE} AS expenses, {_INCOME} AS income
                FROM transactions t WHERE t.user_id = $1 AND NOT t.is_transfer{where}
                GROUP BY 1 ORDER BY month DESC""",
            params,
        ).rows
        return [{**r, "expenses": num(r["expenses"]), "income": num(r["income"])} for r in rows]

    def by_account(self) -> list:
        params = [self.user_id]
        in_period = period_clause(self.period, "t.booked_at", params)
        rows = query(
            f"""SELECT a.id, a.name, a.institution, {_EXPENSE} AS expense, {_INCOME} AS income,
                       COUNT(t.id) AS n
                FROM financial_accounts a
                LEFT JOIN transactions t ON t.account_id = a.id AND t.user_id = a.user_id
                  AND NOT t.is_transfer{in_period}
                WHERE a.user_id = $1
                GROUP BY a.id
                HAVING COUNT(t.id) > 0 OR a.purpose = 'expense'
                ORDER BY expense DESC, a.name""",
            params,
        ).rows
        return [
            {
                "accountId": r["id"],
                "name": r["name"],
                "bank": r["institution"],
                "expense": num(r["expense"]),
                "income": num(r["income"]),
                "txnCount": r["n"],
            }
            for r in rows
        ]

    def review_count(self) -> int:
        return query(
            "SELECT COUNT(*) AS n FROM transactions WHERE user_id = $1 AND needs_review = true",
            [self.user_id],
        ).first["n"]

    def budget_alerts(self) -> int:
        """Budgets of the shown month (else the current one) at 80 % or more."""
        month = self.period.month or this_month()
        return query(
            f"""SELECT COUNT(*) AS n FROM (
                 SELECT b.id FROM budgets b
                 LEFT JOIN transactions t ON t.category_id = b.category_id AND t.user_id = b.user_id
                   AND t.direction = 'debit' AND NOT t.is_transfer
                   AND t.booked_at >= b.month_year
                   AND t.booked_at < {next_month_expr("b.month_year")}
                 WHERE b.user_id = $1 AND b.month_year = $2
                 GROUP BY b.id
                 HAVING COALESCE(SUM(t.amount), 0) >= b.limit_amount * 0.8
               ) x""",
            [self.user_id, f"{month}-01"],
        ).first["n"]


class Summary(APIView):
    def get(self, request):
        q = request.query_params
        period = resolve_period(q)
        account_id = q["accountId"] if is_uuid(q.get("accountId")) else None
        report = _Report(request.user.id, period, account_id)

        totals = report.totals()
        expenses, income = num(totals["expenses"]), num(totals["income"])
        months = report.months()
        counts = [{"month": m["month"], "count": m["count"]} for m in months]
        trend = [] if period.kind == "month" else [m for m in months if period.includes_month(m["month"])]
        worth = query(_NET_WORTH, [request.user.id]).first
        assets, liabilities = num(worth["assets"]), num(worth["liabilities"])
        return Response(
            {
                "accountId": account_id,
                "byAccount": report.by_account(),
                "accountBalances": latest_account_balances(request.user.id),
                "period": period.kind,
                "month": period.month,
                "year": period.year,
                "rangeStart": period.start,
                "rangeEnd": period.end,
                "expenses": expenses,
                "income": income,
                "netCashflow": income - expenses,
                "transactionCount": totals["n"],
                "activeMonths": counts[:12],
                "availableMonths": counts,
                "availableYears": list(dict.fromkeys(m["month"][:4] for m in months)),
                "monthlyTrend": trend[::-1],
                "spendByCategory": report.by_category("debit", "expense"),
                "incomeByCategory": report.by_category("credit", "income"),
                "netWorthAssetsInr": assets,
                "netWorthLiabilitiesInr": liabilities,
                "netWorthInr": assets - liabilities,
                "reviewQueueCount": report.review_count(),
                "budgetAlertsCount": report.budget_alerts(),
            }
        )

"""Read-only merged household views.

Every query takes the household id as $1 and restricts accounts with shared_accounts_sql, the single
consent rule. Raw statement text is never returned.
"""

from ..db import distinct_latest_sql, month_expr, next_month_expr, query
from ..http import ApiError
from ..jscompat import num
from .household_core import (
    budget_status,
    build_net_worth,
    dedupe_joint_net_worth,
    household_transactions_sql,
    shared_accounts_sql,
)
from .period import Period, period_clause

_SHARED = shared_accounts_sql("$1")
_TXNS = household_transactions_sql("$1")
_UNCATEGORISED = "Uncategorised"

_SPENT = "COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) AS spent"
_RECEIVED = "COALESCE(SUM(CASE WHEN t.direction = 'credit' THEN t.amount END), 0) AS received"


def _by_category(household_id, period, direction):
    params = [household_id, direction]
    in_period = period_clause(period, "t.booked_at", params)
    rows = query(
        f"""SELECT c.slug, MIN(c.name) AS name, MIN(c.icon) AS icon,
                   SUM(t.amount) AS total, COUNT(*) AS count
            FROM ({_TXNS}) t
            LEFT JOIN categories c ON c.id = t.category_id
            WHERE t.account_id IN ({_SHARED}) AND t.direction = $2{in_period}
            GROUP BY c.slug
            ORDER BY total DESC""",
        params,
    ).rows
    return [
        {
            "slug": r["slug"],
            "categorySlug": r["slug"],
            "name": r["name"] if r["slug"] else _UNCATEGORISED,
            "icon": r["icon"] if r["slug"] else "❔",
            "total": num(r["total"]),
            "count": r["count"],
        }
        for r in rows
    ]


def summary(household_id, period: Period) -> dict:
    params = [household_id]
    in_period = period_clause(period, "t.booked_at", params)
    totals = query(
        f"""SELECT {_SPENT}, {_RECEIVED}, COUNT(*) AS txn_count
            FROM ({_TXNS}) t WHERE t.account_id IN ({_SHARED}){in_period}""",
        params,
    ).first
    members = query(
        f"""SELECT m.user_id, u.display_name, m.role,
                   (SELECT COUNT(*) FROM financial_accounts a
                     WHERE a.id IN ({_SHARED}) AND a.user_id = m.user_id) AS shared_accounts,
                   {_SPENT}, {_RECEIVED}
            FROM household_members m
            JOIN users u ON u.id = m.user_id
            LEFT JOIN ({_TXNS}) t ON t.user_id = m.user_id
              AND t.account_id IN ({_SHARED}){in_period}
            WHERE m.household_id = $1
            GROUP BY m.user_id, u.display_name, m.role, m.joined_at
            ORDER BY spent DESC, m.joined_at""",
        params,
    ).rows
    months = [
        {
            "month": r["month"],
            "count": r["count"],
            "spent": num(r["spent"]),
            "received": num(r["received"]),
        }
        for r in query(
            f"""SELECT {month_expr('t.booked_at')} AS month, COUNT(*) AS count, {_SPENT}, {_RECEIVED}
                FROM ({_TXNS}) t WHERE t.account_id IN ({_SHARED})
                GROUP BY 1 ORDER BY month DESC""",
            [household_id],
        ).rows
    ]
    trend = [] if period.kind == "month" else [m for m in months if period.includes_month(m["month"])]
    accounts = query(f"SELECT COUNT(*) AS n FROM ({_SHARED}) s", [household_id]).first["n"]
    spent, received = num(totals["spent"]), num(totals["received"])
    return {
        "period": period.kind,
        "month": period.month,
        "year": period.year,
        "rangeStart": period.start,
        "rangeEnd": period.end,
        "spent": spent,
        "received": received,
        "net": received - spent,
        "transactionCount": totals["txn_count"],
        "sharedAccountCount": accounts,
        "spendByCategory": _by_category(household_id, period, "debit"),
        "incomeByCategory": _by_category(household_id, period, "credit"),
        "members": [
            {
                "memberId": r["user_id"],
                "memberName": r["display_name"],
                "role": r["role"],
                "sharedAccountCount": r["shared_accounts"],
                "spent": num(r["spent"]),
                "received": num(r["received"]),
            }
            for r in members
        ],
        "monthlyTrend": trend[::-1],
        "availableMonths": [{"month": m["month"], "count": m["count"]} for m in months],
        "availableYears": list(dict.fromkeys(m["month"][:4] for m in months)),
    }


def transactions(household_id, period: Period, *, limit, offset, member_id=None, category=None):
    """(total, page of rows). `category` is a slug or a name; "Uncategorised" selects rows without one."""
    params = [household_id]
    where = f"t.account_id IN ({_SHARED})" + period_clause(period, "t.booked_at", params)
    if member_id:
        params.append(member_id)
        where += f" AND t.user_id = ${len(params)}"
    if category and category.lower() == _UNCATEGORISED.lower():
        where += " AND t.category_id IS NULL"
    elif category:
        params.append(category)
        where += f" AND (c.slug = ${len(params)} OR lower(c.name) = lower(${len(params)}))"
    source = f"""FROM ({_TXNS}) t
        LEFT JOIN categories c ON c.id = t.category_id
        JOIN financial_accounts a ON a.id = t.account_id
        JOIN users u ON u.id = t.user_id
        WHERE {where}"""
    total = query(f"SELECT COUNT(*) AS count {source}", params).first["count"]
    params += [limit, offset]
    rows = query(
        f"""SELECT t.id, t.booked_at, t.amount, t.direction, t.payee, t.note,
                   c.slug AS category_slug, c.name AS category_name, c.icon AS category_icon,
                   a.name AS account_name, t.user_id AS member_id, u.display_name AS member_name
            {source}
            ORDER BY t.booked_at DESC, t.created_at DESC, t.id
            LIMIT ${len(params) - 1} OFFSET ${len(params)}""",
        params,
    ).rows
    return total, [
        {
            "id": r["id"],
            "bookedAt": r["booked_at"],
            "amount": num(r["amount"]),
            "direction": r["direction"],
            "payee": r["payee"],
            "note": r["note"],
            "categorySlug": r["category_slug"],
            "categoryName": r["category_name"],
            "categoryIcon": r["category_icon"],
            "accountName": r["account_name"],
            "memberId": r["member_id"],
            "memberName": r["member_name"],
        }
        for r in rows
    ]


def net_worth(household_id) -> dict:
    rows = query(
        f"""SELECT a.id AS account_id, a.name AS account_name, a.kind, a.purpose, a.user_id, u.display_name,
                   COALESCE(h.value, 0) AS holdings_value, a.joint_group_id,
                   l.balance_inr AS snapshot_balance, l.as_of_date AS snapshot_date
            FROM financial_accounts a
            JOIN users u ON u.id = a.user_id
            LEFT JOIN (
              SELECT account_id, SUM(COALESCE(quantity * unit_price_inr, 0)) AS value
              FROM holdings WHERE account_id IN ({_SHARED}) GROUP BY account_id
            ) h ON h.account_id = a.id
            LEFT JOIN (
              {distinct_latest_sql("bs", "account_id", "as_of_date", "bs.account_id, bs.balance_inr, bs.as_of_date", f"balance_snapshots bs WHERE bs.account_id IN ({_SHARED})")}
            ) l ON l.account_id = a.id
            WHERE a.id IN ({_SHARED})
            ORDER BY u.display_name, a.name""",
        [household_id],
    ).rows
    return build_net_worth(dedupe_joint_net_worth(rows))


def budgets(household_id, month: str) -> list:
    rows = query(
        f"""SELECT b.id, b.category_slug, b.limit_amount,
                   COALESCE((
                     SELECT MIN(c.name)
                     FROM categories c
                     JOIN household_members hm ON hm.user_id = c.user_id AND hm.household_id = b.household_id
                     WHERE c.slug = b.category_slug
                   ), b.category_slug) AS category_name,
                   (
                     SELECT MIN(c.icon)
                     FROM categories c
                     JOIN household_members hm ON hm.user_id = c.user_id AND hm.household_id = b.household_id
                     WHERE c.slug = b.category_slug
                   ) AS category_icon,
                   COALESCE((
                     SELECT SUM(t.amount)
                     FROM ({_TXNS}) t
                     JOIN categories c ON c.id = t.category_id
                     WHERE t.account_id IN ({_SHARED}) AND t.direction = 'debit' AND c.slug = b.category_slug
                       AND t.booked_at >= b.month_year AND t.booked_at < {next_month_expr("b.month_year")}
                   ), 0) AS spent
            FROM household_budgets b
            WHERE b.household_id = $1 AND b.month_year = $2
            ORDER BY category_name""",
        [household_id, f"{month}-01"],
    ).rows
    return [
        {
            "id": r["id"],
            "categorySlug": r["category_slug"],
            "categoryName": r["category_name"],
            "categoryIcon": r["category_icon"],
            "month": month,
            **budget_status(num(r["limit_amount"]), num(r["spent"])),
        }
        for r in rows
    ]


def set_budget(household_id, slug, month, limit):
    known = query(
        """SELECT 1 FROM categories c
           JOIN household_members hm ON hm.user_id = c.user_id AND hm.household_id = $1
           WHERE c.slug = $2 AND c.kind = 'expense' LIMIT 1""",
        [household_id, slug],
    ).first
    if not known:
        raise ApiError(400, "Unknown expense category for this household.")
    query(
        """INSERT INTO household_budgets (household_id, category_slug, month_year, limit_amount)
           VALUES ($1, $2, $3, $4)
           ON CONFLICT (household_id, category_slug, month_year)
           DO UPDATE SET limit_amount = EXCLUDED.limit_amount""",
        [household_id, slug, f"{month}-01", limit],
    )


def delete_budget(household_id, slug, month):
    done = query(
        """DELETE FROM household_budgets
           WHERE household_id = $1 AND category_slug = $2 AND month_year = $3""",
        [household_id, slug, f"{month}-01"],
    )
    if not done.rowcount:
        raise ApiError(404, "Budget not found.")

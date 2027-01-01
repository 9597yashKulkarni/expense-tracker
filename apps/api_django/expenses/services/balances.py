"""Account balances: printed on statements ('import') or typed in ('manual')."""

from ..db import distinct_latest_sql, query
from ..jscompat import opt_num


def closing_balance(rows):
    """(date, balance) of the latest row that carries a balance; last in file order on ties."""
    best = None
    for row in rows:
        if row.get("balance") is not None and (best is None or row["bookedAt"] >= best[0]):
            best = (row["bookedAt"], float(row["balance"]))
    return best


def record_import_balance(user_id, account_id, as_of, balance):
    """Never overwrites a balance the user typed in for the same day."""
    query(
        """INSERT INTO balance_snapshots (user_id, account_id, as_of_date, balance_inr, source)
           VALUES ($1, $2, $3, $4, 'import')
           ON CONFLICT (account_id, as_of_date) DO UPDATE
             SET balance_inr = EXCLUDED.balance_inr, source = 'import'
             WHERE balance_snapshots.source = 'import'""",
        [user_id, account_id, as_of, balance],
    )


def record_manual_balance(user_id, account_id, as_of, balance):
    query(
        """INSERT INTO balance_snapshots (user_id, account_id, as_of_date, balance_inr, source)
           VALUES ($1, $2, $3, $4, 'manual')
           ON CONFLICT (account_id, as_of_date) DO UPDATE
             SET balance_inr = EXCLUDED.balance_inr, source = 'manual'""",
        [user_id, account_id, as_of, balance],
    )


def latest_account_balances(user_id):
    """Latest balance per account. Expense accounts are always listed so one can be added."""
    latest = distinct_latest_sql(
        "bs",
        "account_id",
        "as_of_date",
        "bs.account_id, bs.balance_inr, bs.source, bs.as_of_date",
        "balance_snapshots bs WHERE bs.user_id = $1",
    )
    rows = query(
        f"""SELECT a.id, a.name, a.institution, a.purpose, s.balance_inr, s.source, s.as_of_date
            FROM financial_accounts a
            LEFT JOIN ({latest}) s ON s.account_id = a.id
            WHERE a.user_id = $1 AND (a.purpose = 'expense' OR s.as_of_date IS NOT NULL)
            ORDER BY a.purpose, a.name""",
        [user_id],
    ).rows
    return {
        "total": sum(
            float(r["balance_inr"])
            for r in rows
            if r["balance_inr"] is not None and r["purpose"] != "liability"
        ),
        "accounts": [
            {
                "accountId": r["id"],
                "name": r["name"],
                "bank": r["institution"],
                "balance": opt_num(r["balance_inr"]),
                "asOf": r["as_of_date"],
                "source": r["source"],
            }
            for r in rows
        ],
    }

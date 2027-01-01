"""Save parsed statement rows into an account, once each."""

from collections import Counter, defaultdict

from django.db import transaction

from ..db import query
from ..http import ApiError
from ..models import FinancialAccount
from ..parsers.row_utils import is_plausible_amount
from .balances import closing_balance, record_import_balance
from .categorize import Categorizer
from .dedupe import dedupe_key
from .transactions import insert_transaction
from .transfers import run_transfer_detection


def _with_fingerprints(user_id, account_id, rows):
    """(row, occurrence, fingerprint): identical rows inside one file are numbered and all kept."""
    seen = Counter()
    out = []
    for row in rows:
        base = dedupe_key(user_id, account_id, row)
        occurrence = seen[base]
        seen[base] += 1
        out.append((row, occurrence, dedupe_key(user_id, account_id, row, occurrence)))
    return out


def _remove_earlier_rows(user_id, account_id, first_day, last_day):
    """Delete this account's statement rows in the range; returns the count and their categories."""
    removed = query(
        """DELETE FROM transactions
           WHERE user_id = $1 AND account_id = $2 AND source = 'statement'
             AND booked_at BETWEEN $3 AND $4
           RETURNING booked_at, direction, payee, category_id""",
        [user_id, account_id, first_day, last_day],
    )
    carried = defaultdict(list)
    for r in removed.rows:
        if r["category_id"]:
            carried[r["booked_at"], r["direction"], r["payee"] or ""].append(r["category_id"])
    return removed.rowcount, carried


def _record_parser(user_id, parsed):
    """Remember which parser read each row so the re-check job can re-read it from raw_text."""
    for txn_id, bank, version, balance in parsed:
        query(
            """UPDATE transactions
                  SET parser_bank = $2, parser_version = $3, prev_balance = $4
                WHERE id = $1 AND user_id = $5""",
            [txn_id, bank, version, balance, user_id],
        )


@transaction.atomic
def import_statement_batch(user_id, account_id, rows, *, incremental=True, replace=False, source="statement"):
    """`replace` first deletes this account's statement rows in the file's date range.

    One database transaction: a failure part-way leaves the earlier rows in place.
    """
    account = FinancialAccount.objects.filter(id=account_id, user_id=user_id).first()
    if not account:
        raise ApiError(400, "Invalid account")

    entries = _with_fingerprints(user_id, account_id, sorted(rows, key=lambda r: r["bookedAt"]))
    start = 0
    watermark = account.last_import_fingerprint
    if incremental and not replace and watermark:
        start = next((i + 1 for i, e in enumerate(entries) if e[2] == watermark), 0)

    replaced, carried = 0, {}
    if replace and entries:
        replaced, carried = _remove_earlier_rows(
            user_id, account_id, entries[0][0]["bookedAt"], entries[-1][0]["bookedAt"]
        )

    counts = Counter()
    parsed = []
    categorizer = Categorizer(user_id, bulk=True)
    for row, occurrence, _ in entries[start:]:
        if not is_plausible_amount(row["amount"]):
            counts["rejected"] += 1
            continue
        earlier = carried.get((row["bookedAt"], row["direction"], row.get("payee") or ""))
        raw_text = next((row[k] for k in ("rawText", "note", "payee") if row.get(k) is not None), None)
        result = insert_transaction(
            user_id,
            account_id,
            {**row, "rawText": raw_text},
            category_id=earlier.pop(0) if earlier else None,
            source=source,
            occurrence=occurrence,
            categorizer=categorizer,
        )
        if not result.id:
            counts["duplicates"] += 1
            continue
        counts["inserted"] += 1
        counts["needs_review"] += not result.category_id
        if row.get("bank"):
            parsed.append((result.id, row["bank"], row.get("parserVersion"), row.get("prevBalance")))
    _record_parser(user_id, parsed)

    if entries:
        FinancialAccount.objects.filter(id=account_id, user_id=user_id).update(
            last_import_fingerprint=entries[-1][2]
        )
    closing = closing_balance(rows)
    if closing:
        record_import_balance(user_id, account_id, *closing)
    paired = run_transfer_detection(user_id)["paired"] if counts["inserted"] else 0

    return {
        "transfersPaired": paired,
        "inserted": counts["inserted"],
        "replaced": replaced,
        "duplicates": counts["duplicates"],
        "rejected": counts["rejected"],
        "skippedBeforeWatermark": start,
        "needsReview": counts["needs_review"],
        "processed": len(entries) - start,
        "parsed": len(rows),
    }

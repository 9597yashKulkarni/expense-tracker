"""Re-check stored statement and email rows by reading their raw_text again with today's parsers."""

from collections import Counter

from django.db import IntegrityError, transaction

from ..db import query
from ..jscompat import cents
from ..models import Category
from ..parsers.balance_chain import PARSER_VERSION
from ..parsers.reparse_row import balance_candidates_from_raw, infer_parser_bank, rederive_row
from .categories import kind_for
from .categorize import Categorizer
from .dedupe import dedupe_key
from .merchant import merchant_key

MAX_PREVIEW = 500
MAX_COLLISIONS = 100
MAX_OCCURRENCE = 200

SKIP_LABELS = {
    "no_raw_text": "No stored source text",
    "no_parser_for_row": "Imported by a parser that cannot re-read rows",
    "no_reparse_support": "Imported by a parser that cannot re-read rows",
    "unreadable": "Stored text could not be read again",
    "no_row_start": "Stored text is not a statement row",
    "raw_text_truncated": "Stored text was cut short",
    "no_header": "Spreadsheet header not stored",
    "not_spreadsheet_raw": "Not a spreadsheet row",
    "unverified": "Re-read amount could not be checked against the running balance",
}


def _best_reading(row, bank):
    """(result, previous balance used). Glued text can give several previous balances; the one that
    makes the amount agree with the balance to the paisa wins."""
    if row["prev_balance"] is not None:
        options = [row["prev_balance"]]
    else:
        options = [*balance_candidates_from_raw(bank, row["prev_raw"]), None]
    best = used = None
    for prev in options:
        attempt = rederive_row(bank, row["source"], row["raw_text"], prev)
        if not attempt["ok"]:
            best = best or attempt
            continue
        chain = attempt["confidence"] == "chain"
        if not best or not best["ok"] or (chain and best["confidence"] != "chain"):
            best, used = attempt, prev
        if chain:
            break
    return best, used


def evaluate_row(row, include_payee=True) -> dict:
    """What today's parser says about a stored row: status 'unchanged', 'change' or 'skipped'."""
    bank = infer_parser_bank(row["parser_bank"], row["source"], row["raw_text"])
    if bank == "unknown":
        return {"status": "skipped", "reason": "no_reparse_support"}
    res, prev = _best_reading(row, bank)
    if not res["ok"]:
        return {"status": "skipped", "reason": res["reason"]}

    new = {
        "bookedAt": res.get("bookedAt") or row["booked_at"],
        "amount": res["amount"],
        "direction": res["direction"],
        "payee": res.get("payee") if include_payee else row["payee"],
    }
    fields = []
    if cents(new["amount"]) != cents(row["amount"]):
        fields.append("amount")
    if new["direction"] != row["direction"]:
        fields.append("direction")
    if (new["payee"] or "").strip() != (row["payee"] or "").strip():
        fields.append("payee")
    if new["bookedAt"] != row["booked_at"]:
        fields.append("bookedAt")

    if not fields:
        stamp = None
        if res["trusted"]:
            stamp = (bank, prev if res["confidence"] == "chain" else row["prev_balance"])
        return {"status": "unchanged", "stamp": stamp}
    if not res["trusted"]:
        return {"status": "skipped", "reason": "unverified"}
    return {
        "status": "change",
        "new": new,
        "fields": fields,
        "confidence": res["confidence"],
        "stamp": (bank, prev),
    }


def assign_dedupe_key(user_id, row, new, holders) -> dict:
    """{'key'} for the corrected row, or {'collision'}.

    A key held by a row with the same source text means a duplicate. Look-alikes with different text
    take the next free occurrence, as the importer does within one file.
    """
    for occurrence in range(MAX_OCCURRENCE + 1):
        key = dedupe_key(user_id, row["account_id"], new, occurrence)
        holder_id, holder_raw = holders.get(key, (None, None))
        if holder_id in (None, row["id"]):
            return {"key": key}
        if holder_raw and holder_raw == row["raw_text"]:
            return {"collision": {"reason": "duplicate", "conflictsWith": holder_id, "key": key}}
    return {"collision": {"reason": "no_free_key", "conflictsWith": None}}


def _load_rows(user_id, account_id, first_day, last_day):
    params = [user_id]
    account_sql = range_sql = ""
    if account_id:
        params.append(account_id)
        account_sql = f" AND t.account_id = ${len(params)}"
    if first_day:
        params.append(first_day)
        range_sql += f" AND x.booked_at >= ${len(params)}"
    if last_day:
        params.append(last_day)
        range_sql += f" AND x.booked_at <= ${len(params)}"
    return query(
        f"""SELECT x.id, x.account_id, x.booked_at, CAST(x.amount AS DOUBLE PRECISION) AS amount,
                   x.direction, x.payee, x.note, x.source, x.dedupe_key, x.raw_text, x.category_id,
                   x.needs_review, x.parser_bank, x.parser_version,
                   CAST(x.prev_balance AS DOUBLE PRECISION) AS prev_balance, x.prev_raw
            FROM (
              SELECT t.*, LAG(t.raw_text) OVER (
                PARTITION BY t.account_id, t.source ORDER BY t.booked_at, t.created_at, t.id
              ) AS prev_raw
              FROM transactions t
              WHERE t.user_id = $1 AND t.source IN ('statement', 'email'){account_sql}
            ) x
            WHERE true{range_sql}
            ORDER BY x.account_id, x.booked_at, x.created_at, x.id""",
        params,
    ).rows


def _key_holders(user_id, targets) -> dict:
    """dedupe key -> (id, raw_text) of every row on the accounts and dates being written."""
    if not targets:
        return {}
    params = [user_id]
    pairs = []
    for account_id, booked_at in targets:
        a = len(params) + 1
        params.extend([account_id, booked_at])
        pairs.append(f"(t.account_id = ${a} AND t.booked_at = ${a + 1})")
    rows = query(
        f"""SELECT t.id, t.dedupe_key, t.raw_text
            FROM transactions t
            WHERE t.user_id = $1 AND t.dedupe_key IS NOT NULL
              AND ({' OR '.join(pairs)})""",
        params,
    ).rows
    return {r["dedupe_key"]: (r["id"], r["raw_text"]) for r in rows}


def _category_outcome(row, new, categories, categorizer) -> dict:
    """Keep the category unless its kind no longer fits the direction; then categorise again."""

    def brief(category_id):
        cat = categories.get(category_id)
        return {"id": category_id, "name": cat.name if cat else "Category"} if category_id else None

    current = row["category_id"] if row["category_id"] in categories else None
    if current and categories[current].kind == kind_for(new["direction"]):
        kept = brief(current)
        impact = {"action": "kept", "from": kept, "to": kept}
        return {"id": current, "needs_review": row["needs_review"], "impact": impact}
    found = categorizer.resolve(
        payee=new["payee"], note=row["note"], raw_text=row["raw_text"], direction=new["direction"]
    ).category_id
    if current:
        action = "replaced" if found else "cleared"
    else:
        action = "assigned" if found else "still_uncategorised"
    impact = {"action": action, "from": brief(current), "to": brief(found)}
    return {"id": found, "needs_review": not found, "impact": impact}


def _collision_row(row, new, collision) -> dict:
    return {
        "id": row["id"],
        "bookedAt": row["booked_at"],
        "amount": row["amount"],
        "direction": row["direction"],
        "payee": row["payee"],
        "newAmount": new["amount"],
        "newDirection": new["direction"],
        **collision,
    }


def _apply(user_id, row, ev, key, category) -> bool:
    new = ev["new"]
    bank, prev_balance = ev["stamp"]
    try:
        with transaction.atomic():
            query(
                """UPDATE transactions
                      SET booked_at = $3, amount = $4, direction = $5, payee = $6, dedupe_key = $7,
                          category_id = $8, needs_review = $9,
                          parser_bank = $10, parser_version = $11, prev_balance = $12, merchant_key = $13
                    WHERE id = $1 AND user_id = $2""",
                [
                    row["id"],
                    user_id,
                    new["bookedAt"],
                    new["amount"],
                    new["direction"],
                    (new["payee"] or "").strip() or None,
                    key,
                    category["id"],
                    category["needs_review"],
                    bank,
                    PARSER_VERSION,
                    prev_balance,
                    merchant_key(new["payee"], row["raw_text"]),
                ],
            )
            query(
                """UPDATE financial_accounts SET last_import_fingerprint = $3
                   WHERE id = $1 AND user_id = $2 AND last_import_fingerprint = $4""",
                [row["account_id"], user_id, key, row["dedupe_key"]],
            )
        return True
    except IntegrityError:
        return False


@transaction.atomic
def run_reparse(user_id, *, account_id=None, first_day=None, last_day=None, dry_run=True, include_payee=True):
    rows = _load_rows(user_id, account_id, first_day, last_day)
    categories = {str(c.id): c for c in Category.objects.filter(user_id=user_id)}
    categorizer = Categorizer(user_id)
    evaluated = [(row, evaluate_row(row, include_payee)) for row in rows]
    holders = _key_holders(
        user_id,
        {(r["account_id"], ev["new"]["bookedAt"]) for r, ev in evaluated if ev["status"] == "change"},
    )

    skipped = Counter()
    unchanged = 0
    stamps, collisions, changes = [], [], []
    for row, ev in evaluated:
        if ev["status"] == "skipped":
            skipped[ev["reason"]] += 1
            continue
        if ev["status"] == "unchanged":
            unchanged += 1
            if ev["stamp"] and (row["parser_bank"] is None or row["parser_version"] is None):
                stamps.append((row["id"], *ev["stamp"]))
            continue
        assigned = assign_dedupe_key(user_id, row, ev["new"], holders)
        if "collision" in assigned:
            collisions.append(_collision_row(row, ev["new"], assigned["collision"]))
            continue
        holders.pop(row["dedupe_key"], None)
        holders[assigned["key"]] = (row["id"], row["raw_text"])
        category = _category_outcome(row, ev["new"], categories, categorizer)
        if not dry_run and not _apply(user_id, row, ev, assigned["key"], category):
            conflict = {"reason": "duplicate", "conflictsWith": None}
            collisions.append(_collision_row(row, ev["new"], conflict))
            continue
        changes.append(
            {
                "id": row["id"],
                "accountId": row["account_id"],
                "bookedAt": row["booked_at"],
                "fields": ev["fields"],
                "confidence": ev["confidence"],
                "old": {
                    "bookedAt": row["booked_at"],
                    "amount": row["amount"],
                    "direction": row["direction"],
                    "payee": row["payee"],
                },
                "new": ev["new"],
                "categoryImpact": category["impact"],
            }
        )

    if stamps and not dry_run:
        for txn_id, bank, balance in stamps:
            query(
                """UPDATE transactions
                      SET parser_bank = $2, parser_version = $5, prev_balance = COALESCE(prev_balance, $3)
                    WHERE id = $1 AND user_id = $4 AND parser_bank IS NULL""",
                [txn_id, bank, balance, user_id, PARSER_VERSION],
            )

    return {
        "dryRun": dry_run,
        "considered": len(rows),
        "updated": len(changes),
        "unchanged": unchanged,
        "skipped": skipped.total(),
        "collisions": len(collisions),
        "changes": changes[:MAX_PREVIEW],
        "changesTruncated": len(changes) > MAX_PREVIEW,
        "skippedReasons": [
            {"reason": reason, "label": SKIP_LABELS.get(reason, reason), "count": n}
            for reason, n in skipped.items()
        ],
        "collisionRows": collisions[:MAX_COLLISIONS],
    }

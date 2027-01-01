"""Insert one transaction: categorise, mark personal, and refuse duplicates."""

from dataclasses import dataclass

from ..db import query, utc_now
from .categorize import Categorizer
from .dedupe import dedupe_key
from .merchant import merchant_key


@dataclass(frozen=True)
class Inserted:
    id: str | None  # None: an identical row already exists
    dedupe_key: str
    category_id: str | None = None


def clean(text):
    return (text or "").strip() or None


def insert_transaction(
    user_id, account_id, row: dict, *, category_id=None, source="manual", occurrence=0, categorizer=None
) -> Inserted:
    direction = row["direction"]
    key = merchant_key(row.get("payee"), row.get("rawText"))
    if not category_id:
        category_id = (
            (categorizer or Categorizer(user_id))
            .resolve(
                payee=row.get("payee"),
                note=row.get("note"),
                raw_text=row.get("rawText"),
                direction=direction,
                key=key,
            )
            .category_id
        )
    fingerprint = dedupe_key(user_id, account_id, row, occurrence)
    # Explicit strictly-increasing UTC timestamp (now() is constant within a transaction and
    # lists, joint matching and the re-check job rely on created_at for row order within a day).
    # Personal when the account defaults to personal or the merchant was marked personal.
    created = query(
        """INSERT INTO transactions
             (user_id, account_id, category_id, booked_at, amount, direction,
              payee, note, source, dedupe_key, raw_text, needs_review, merchant_key, is_personal,
              created_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13,
             COALESCE((SELECT default_personal FROM financial_accounts WHERE id = $2 AND user_id = $1), false)
             OR ($13 <> '' AND EXISTS (
               SELECT 1 FROM personal_merchants WHERE user_id = $1 AND merchant_key = $13)),
             $14)
           ON CONFLICT DO NOTHING
           RETURNING id""",
        [
            user_id,
            account_id,
            category_id,
            row["bookedAt"],
            row["amount"],
            direction,
            clean(row.get("payee")),
            clean(row.get("note")),
            source,
            fingerprint,
            row.get("rawText"),
            not category_id,
            key,
            utc_now(),
        ],
    ).first
    if not created:
        return Inserted(None, fingerprint)
    if categorizer:
        categorizer.remember(key, direction, category_id, row["bookedAt"])
    return Inserted(created["id"], fingerprint, category_id)

"""Transaction identity. The hash input must stay byte-identical to the Node API's."""

import hashlib

from ..jscompat import num_str


def dedupe_key(user_id, account_id, row: dict, occurrence: int = 0) -> str:
    ref = row.get("externalRef") or row.get("payee") or ""
    suffix = f"|#{occurrence}" if occurrence > 0 else ""
    raw = (
        f"{user_id}|{account_id}|{row['bookedAt']}|{num_str(row['amount'])}|{row['direction']}|{ref}{suffix}"
    )
    return hashlib.sha256(raw.encode("utf-8", "surrogatepass")).hexdigest()[:32]

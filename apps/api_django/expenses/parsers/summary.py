"""Upload preview: detected bank, rows validated against the balance, and whether the file reconciles."""

from ..jscompat import cents, js_round
from .balance_chain import empty_stats
from .bank_formats import BANK_LABELS


def row_problem(r):
    """Why a row deserves a look before saving, or None when it checked out."""
    how = r.get("confidence")
    if how == "movement":
        return "The printed amount was unclear, so the change in balance was used"
    if how == "printed" or _contradicts_balance(r):
        return "The amount does not match the change in balance"
    if how == "column":
        return "There is no earlier balance to check this amount against"
    if how == "heuristic":
        return "The amount or type could not be confirmed"
    return None


def _contradicts_balance(r) -> bool:
    prev, balance = r.get("prevBalance"), r.get("balance")
    if prev is None or balance is None:
        return False
    signed = r["amount"] if r["direction"] == "credit" else -r["amount"]
    return cents(prev) + cents(signed) != cents(balance)


def table_stats(rows, unread) -> dict:
    """Counts for rows read from table cells."""
    chain = sum(r["confidence"] == "chain" for r in rows)
    printed = sum(_contradicts_balance(r) for r in rows if r["confidence"] != "chain")
    return {
        "chain": chain,
        "printed": printed,
        "column": len(rows) - chain - printed,
        "unreadable": len(unread),
    }


def build_parse_summary(
    rows, bank, detection=None, stats=None, opening=None, closing=None, fmt="pdf"
) -> dict:
    totals = {"debit": [0, 0], "credit": [0, 0]}
    for r in rows:
        t = totals["credit" if r["direction"] == "credit" else "debit"]
        t[0] += 1
        t[1] += cents(r["amount"])
    dates = [r["bookedAt"] for r in rows]

    s = {**empty_stats(), **(stats or {})}
    checked = s["chain"]
    mismatched = s["movement"] + s["printed"]
    total = len(rows)

    if opening is None and rows:
        first = rows[0]
        if first.get("prevBalance") is not None:
            opening = first["prevBalance"]
        elif first.get("balance") is not None:
            signed = first["amount"] if first["direction"] == "credit" else -first["amount"]
            opening = js_round((first["balance"] - signed) * 100) / 100

    reconciles = None
    if opening is not None and closing is not None and total:
        reconciles = cents(opening) + totals["credit"][1] - totals["debit"][1] == cents(closing)

    warnings = []
    if s["unreadable"]:
        warnings.append(
            f"{s['unreadable']} row(s) in the table could not be read and were left out."
        )
    if mismatched:
        warnings.append(
            f"{mismatched} row(s) did not match the running balance; their amount was taken from the "
            "balance movement or the printed column."
        )
    if s["column"] and (checked or mismatched):
        warnings.append(f"{s['column']} row(s) had no earlier balance to check against.")
    if reconciles is False:
        warnings.append(
            "Opening balance + credits - debits does not equal the closing balance; some rows may be "
            "missing or misread."
        )
    if bank in ("generic", "legacy"):
        warnings.append(
            "Layout not recognised; rows were read with generic line rules. Check the amounts before saving."
        )

    confidence = "low"
    if total and checked / total >= 0.9 and reconciles is not False:
        confidence = "high"
    elif total and (checked + mismatched) / total >= 0.5:
        confidence = "medium"

    return {
        "bank": bank,
        "bankLabel": BANK_LABELS.get(bank, bank),
        "format": fmt,
        "detectedBy": {
            "brandText": bool(detection.get("brand")),
            "tableHeader": bool(detection.get("header")),
            "layout": detection.get("layout"),
        }
        if detection
        else None,
        "confidence": confidence,
        "parsed": total,
        "debits": {"count": totals["debit"][0], "total": totals["debit"][1] / 100},
        "credits": {"count": totals["credit"][0], "total": totals["credit"][1] / 100},
        "firstDate": min(dates, default=None),
        "lastDate": max(dates, default=None),
        "openingBalance": opening,
        "closingBalance": closing,
        "balanceChecked": checked,
        "balanceMismatches": mismatched,
        "withoutBalanceCheck": s["column"],
        "unreadable": s["unreadable"],
        "reconciles": reconciles,
        "warnings": warnings,
    }

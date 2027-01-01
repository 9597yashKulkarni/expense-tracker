"""Rows of an upload that need the user's eye, and the user's corrections to them.

Ids are positions in the parsed file ("r12" a readable row, "u0" one that was left out). The file is
read again on saving, so the same file always gives the same ids.
"""

from ..http import ApiError
from ..parsers.summary import row_problem

EDITED = "Corrected at import: "


def attention_rows(rows, issues) -> list:
    """Flagged and left-out rows in file order."""
    out = []
    by_position = {}
    for n, issue in enumerate(issues):
        by_position.setdefault(issue["position"], []).append((n, issue))
    for i in range(len(rows) + 1):
        for n, issue in by_position.get(i, []):
            fields = ("bookedAt", "prevBalance", "balance", "rawText", "reason")
            out.append({"id": f"u{n}", "included": False, **{k: issue[k] for k in fields}})
        reason = row_problem(rows[i]) if i < len(rows) else None
        if reason:
            fields = ("bookedAt", "payee", "direction", "amount", "prevBalance", "balance", "rawText")
            found = {k: rows[i].get(k) for k in fields}
            out.append({"id": f"r{i}", "included": True, "reason": reason, **found})
    return out


def apply_corrections(rows, issues, corrections) -> list:
    """Rows to save. Untouched flagged rows are kept as read; untouched left-out rows stay out."""
    known = {f"r{i}" for i in range(len(rows))} | {f"u{n}" for n in range(len(issues))}
    by_id = {c["id"]: c for c in corrections}
    if not by_id.keys() <= known or len(by_id) != len(corrections):
        raise ApiError(400, "The corrections do not belong to this file. Choose the file again.")

    added = {}
    for n, issue in enumerate(issues):
        c = by_id.get(f"u{n}")
        if c and c["include"]:
            added.setdefault(issue["position"], []).append(_corrected(issue, c))
    out = []
    for i in range(len(rows) + 1):
        out.extend(added.get(i, []))
        if i == len(rows):
            break
        c = by_id.get(f"r{i}")
        if not c:
            out.append(rows[i])
        elif c["include"]:
            out.append(_corrected(rows[i], c))
    return out


def _corrected(source, c) -> dict:
    """No parser details, and marked text: the re-check must not undo what the user typed."""
    row = {
        "bookedAt": c["bookedAt"],
        "amount": c["amount"],
        "direction": c["direction"],
        "rawText": f"{EDITED}{source['rawText']}",
    }
    if c.get("payee"):
        row["payee"] = c["payee"]
    if source.get("balance") is not None:
        row["balance"] = source["balance"]
    return row

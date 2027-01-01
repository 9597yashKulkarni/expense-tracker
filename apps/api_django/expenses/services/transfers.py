"""Pair the two sides of a transfer between own accounts, or accounts shared with the household."""

import re
import uuid
from collections import Counter
from dataclasses import dataclass
from datetime import date

from django.db import transaction

from ..db import days_diff_expr, in_clause, query
from ..http import ApiError
from ..jscompat import cents
from .household_core import shared_accounts_sql

AUTO_WINDOW_DAYS = 1
SUGGEST_WINDOW_DAYS = 3

_SELF_TRANSFER = re.compile(
    r"\b(own\s+a/?c|own\s+account|self\s+transfer|transfer\s+to\s+self|to\s+self|a/?c\s+to\s+a/?c"
    r"|account\s+to\s+account|between\s+own|inter\s*account)\b",
    re.IGNORECASE,
)
_NAME_NOISE = frozenset(
    "upi neft imps rtgs cr dr mr mrs ms shri smt sri to from by bank ltd ac account savings saving "
    "current the and ref txn transfer payment".split()
)


@dataclass
class Row:
    id: str
    account_id: str
    booked_at: str
    amount: float
    direction: str
    user_id: str | None = None
    payee: str | None = None
    note: str | None = None
    raw_text: str | None = None
    is_transfer: bool = False
    transfer_pair_id: str | None = None
    transfer_source: str | None = None
    account_name: str | None = None
    owner_name: str | None = None
    is_personal: bool = False
    mine: bool = False
    shared: bool = False


@dataclass(frozen=True)
class Edge:
    debit: Row
    credit: Row
    days: int


@dataclass(frozen=True)
class NameHint:
    label: str
    kind: str  # 'self' | 'account' | 'member'


def days_between(a: str, b: str) -> int:
    return abs((date.fromisoformat(a) - date.fromisoformat(b)).days)


def looks_like_self_transfer(text) -> bool:
    return _SELF_TRANSFER.search(str(text or "")) is not None


def is_pairable(row: Row) -> bool:
    """Not linked yet, and not explicitly un-flagged by the user."""
    return not row.transfer_pair_id and (row.is_transfer or not row.transfer_source)


def same_user(a: Row, b: Row) -> bool:
    return a.user_id == b.user_id


def cross_user_ok(a: Row, b: Row) -> bool:
    """Different users match only when both accounts are shared with the household."""
    return same_user(a, b) or (a.shared and b.shared)


def _name_tokens(text) -> list:
    words = re.sub(r"[^a-z\s]", " ", str(text or "").lower()).split()
    return [w for w in words if w not in _NAME_NOISE]


def match_name_hint(payee, note, names):
    """Known name in a narration. Needs two real (non-initial) tokens and at most one missing."""
    text = _name_tokens(f"{payee or ''} {note or ''}")
    if not text:
        return None

    def matches(x, t):
        if x == t or (len(x) == 1 and x == t[0]):
            return True
        return len(x) >= 3 and len(t) >= 3 and (t.startswith(x) or x.startswith(t))

    for name in names:
        wanted = _name_tokens(name.label)
        if len(wanted) < 2:
            continue
        hits = [next((x for x in text if matches(x, t)), None) for t in wanted]
        hits = [h for h in hits if h]
        if sum(len(h) > 1 for h in hits) >= 2 and len(hits) >= len(wanted) - 1:
            return name
    return None


def candidate_edges(rows, window_days, edge_ok) -> list:
    """Debit/credit pairs: different accounts, equal amount, dates within the window."""
    by_amount = {}
    for r in rows:
        side = by_amount.setdefault(cents(r.amount), ([], []))
        side[0 if r.direction == "debit" else 1].append(r)
    edges = []
    for debits, credits in by_amount.values():
        for d in debits:
            for c in credits:
                if d.account_id == c.account_id or not edge_ok(d, c):
                    continue
                days = days_between(d.booked_at, c.booked_at)
                if days <= window_days:
                    edges.append(Edge(d, c, days))
    return edges


def detect_pairs(rows, window_days=AUTO_WINDOW_DAYS, edge_ok=cross_user_ok) -> list:
    """Confident pairs, closest dates first.

    An edge is skipped while either side has another free candidate at the same distance in a
    different account or on a different date; those are offered as suggestions instead.
    """
    edges = candidate_edges([r for r in rows if is_pairable(r)], window_days, edge_ok)
    edges.sort(key=lambda e: (e.days, e.debit.booked_at, e.debit.id))
    by_debit, by_credit = {}, {}
    for e in edges:
        by_debit.setdefault(e.debit.id, []).append(e)
        by_credit.setdefault(e.credit.id, []).append(e)
    used = set()

    def rivals(others, side, e):
        mine = getattr(e, side)
        for x in others:
            other = getattr(x, side)
            if (
                other.id != mine.id
                and x.days == e.days
                and other.id not in used
                and (other.account_id, other.booked_at) != (mine.account_id, mine.booked_at)
            ):
                return True
        return False

    pairs = []
    for e in edges:
        if e.debit.id in used or e.credit.id in used:
            continue
        if rivals(by_debit[e.debit.id], "credit", e) or rivals(by_credit[e.credit.id], "debit", e):
            continue
        used |= {e.debit.id, e.credit.id}
        pairs.append(e)
    return pairs


def suggest(rows, names=(), mine_only=False, edge_ok=cross_user_ok, window_days=SUGGEST_WINDOW_DAYS):
    """(edges, singles): weaker or ambiguous pairs, plus unpaired rows whose narration names a known
    person or an own-account transfer. Singles are (row, hint or None)."""
    pairable = [r for r in rows if is_pairable(r)]
    auto = {i for e in detect_pairs(pairable, edge_ok=same_user) for i in (e.debit.id, e.credit.id)}
    remaining = [r for r in pairable if r.id not in auto]
    edges = [
        e
        for e in candidate_edges(remaining, window_days, edge_ok)
        if not mine_only or e.debit.mine or e.credit.mine
    ]
    edges.sort(key=lambda e: (e.days, e.debit.booked_at))
    in_pair = {i for e in edges for i in (e.debit.id, e.credit.id)}
    singles = []
    for r in remaining:
        if r.id in in_pair or r.is_transfer or (mine_only and not r.mine):
            continue
        hint = match_name_hint(r.payee, r.note, names)
        if hint or looks_like_self_transfer(f"{r.payee or ''} {r.note or ''} {r.raw_text or ''}"):
            singles.append((r, hint))
    return edges, singles


def unambiguous(edges) -> list:
    """Edges whose two rows appear in no other suggestion."""
    count = Counter(i for e in edges for i in (e.debit.id, e.credit.id))
    return [e for e in edges if count[e.debit.id] == 1 and count[e.credit.id] == 1]


# ---- database ----

_SELECT = """SELECT t.id, t.user_id, t.account_id, t.booked_at, CAST(t.amount AS DOUBLE PRECISION) AS amount, t.direction,
         t.payee, t.note, t.raw_text, t.is_transfer, t.transfer_pair_id, t.transfer_source, t.is_personal,
         a.name AS account_name, u.display_name AS owner_name
    FROM transactions t
    JOIN financial_accounts a ON a.id = t.account_id JOIN users u ON u.id = t.user_id"""
_PAIRABLE = "t.transfer_pair_id IS NULL AND (t.is_transfer = true OR t.transfer_source IS NULL)"


def household_id_of(user_id):
    row = query("SELECT household_id FROM household_members WHERE user_id = $1", [user_id]).first
    return row["household_id"] if row else None


class _Scope:
    """The user, their household, and which accounts are shared with it."""

    def __init__(self, user_id):
        self.user_id = user_id
        self.household_id = household_id_of(user_id)
        self.shared_ids = set()
        if self.household_id:
            self.shared_ids = {
                r["id"] for r in query(shared_accounts_sql("$1"), [self.household_id]).rows
            }

    def rows(self, sql, params) -> list:
        return [
            Row(**r, mine=r["user_id"] == self.user_id, shared=r["account_id"] in self.shared_ids)
            for r in query(sql, params).rows
        ]

    def pool(self) -> list:
        """Own pairable rows plus other members' in shared accounts (never personal ones)."""
        rows = self.rows(f"{_SELECT} WHERE t.user_id = $1 AND {_PAIRABLE}", [self.user_id])
        if self.shared_ids:
            rows += self.rows(
                f"""{_SELECT} WHERE t.user_id <> $2 AND t.is_personal = false AND {_PAIRABLE}
                    AND t.account_id IN ({shared_accounts_sql("$1")})""",
                [self.household_id, self.user_id],
            )
        return rows


def _link(debit_id, credit_id, source):
    params = [str(uuid.uuid4()), source]
    ids_sql = in_clause([debit_id, credit_id], params)
    query(
        f"""UPDATE transactions
            SET is_transfer = true, transfer_pair_id = $1, transfer_source = $2, needs_review = false
            WHERE id IN {ids_sql}""",
        params,
    )


def _release(rows):
    """Unlink the given rows together with their partners, whoever owns those."""
    pair_ids = [r.transfer_pair_id for r in rows if r.transfer_pair_id]
    if pair_ids:
        params = []
        ids_sql = in_clause(pair_ids, params)
        query(
            f"""UPDATE transactions SET is_transfer = false, transfer_pair_id = NULL, transfer_source = 'manual'
                WHERE transfer_pair_id IN {ids_sql}""",
            params,
        )


@transaction.atomic
def run_transfer_detection(user_id) -> dict:
    pairs = [
        e
        for e in detect_pairs(_Scope(user_id).pool(), edge_ok=same_user)
        if e.debit.mine or e.credit.mine
    ]
    for e in pairs:
        _link(e.debit.id, e.credit.id, "auto")
    return {
        "paired": len(pairs),
        "transactionsFlagged": len(pairs) * 2,
        "crossUserPaired": sum(not (e.debit.mine and e.credit.mine) for e in pairs),
    }


def load_name_hints(user_id) -> list:
    names = [
        NameHint(r["display_name"], "self")
        for r in query("SELECT display_name FROM users WHERE id = $1", [user_id]).rows
    ]
    for a in query(
        "SELECT name, institution FROM financial_accounts WHERE user_id = $1", [user_id]
    ).rows:
        names.append(NameHint(a["name"], "account"))
        if a["institution"]:
            names.append(NameHint(f"{a['institution']} {a['name']}", "account"))
    names += [
        NameHint(r["display_name"], "member")
        for r in query(
            """SELECT u.display_name FROM household_members me
               JOIN household_members hm ON hm.household_id = me.household_id AND hm.user_id <> me.user_id
               JOIN users u ON u.id = hm.user_id
               WHERE me.user_id = $1""",
            [user_id],
        ).rows
    ]
    return names


def _view(r: Row) -> dict:
    return {
        "id": r.id,
        "accountId": r.account_id,
        "accountName": r.account_name,
        "bookedAt": r.booked_at,
        "amount": r.amount,
        "direction": r.direction,
        "payee": r.payee,
        "mine": r.mine,
        "ownerName": None if r.mine else r.owner_name,
    }


def _single_reason(r: Row, hint) -> str:
    if not hint:
        return "Narration says own-account transfer but no matching row found"
    if r.direction == "credit":
        return f"Looks like money from {hint.label}"
    return f"Looks like money sent to {hint.label}"


def suggestions(user_id) -> dict:
    edges, singles = suggest(_Scope(user_id).pool(), load_name_hints(user_id), mine_only=True)
    return {
        "pairs": [
            {
                "kind": "pair",
                "days": e.days,
                "reason": "Several matching rows - pick the right one"
                if e.days <= AUTO_WINDOW_DAYS
                else f"Same amount, {e.days} days apart",
                "crossUser": not (e.debit.mine and e.credit.mine),
                "debit": _view(e.debit),
                "credit": _view(e.credit),
            }
            for e in edges
        ],
        "singles": [
            {
                "kind": "single",
                "reason": _single_reason(r, hint),
                "hint": {"name": hint.label, "kind": hint.kind} if hint else None,
                "transaction": _view(r),
            }
            for r, hint in singles
        ],
    }


@transaction.atomic
def accept_suggestions(user_id) -> dict:
    edges, _ = suggest(_Scope(user_id).pool(), mine_only=True)
    accepted = unambiguous(edges)
    for e in accepted:
        _link(e.debit.id, e.credit.id, "manual")
    return {"paired": len(accepted), "skippedAmbiguous": len(edges) - len(accepted)}


@transaction.atomic
def pair_transactions(user_id, id_a, id_b):
    """Link two rows. One must be the user's; the other may sit in a household-shared account."""
    if id_a == id_b:
        raise ApiError(400, "Pick two different transactions")
    rows = _Scope(user_id).rows(f"{_SELECT} WHERE t.id IN ($1, $2)", [id_a, id_b])
    rows = [r for r in rows if r.mine or (r.shared and not r.is_personal)]
    if len(rows) != 2 or not any(r.mine for r in rows):
        raise ApiError(404, "Transaction not found")
    a, b = rows
    if a.account_id == b.account_id:
        raise ApiError(400, "Transfers must be between two different accounts")
    if a.direction == b.direction:
        raise ApiError(400, "One row must be a debit and the other a credit")
    if cents(a.amount) != cents(b.amount):
        raise ApiError(400, "Amounts must match")
    if not cross_user_ok(a, b):
        raise ApiError(
            403, "Both accounts must be shared with the household to link across members"
        )
    if any(not r.mine and r.transfer_pair_id for r in rows):
        raise ApiError(409, "That transaction is already linked to another transfer")
    _release([r for r in rows if r.mine])
    debit, credit = (a, b) if a.direction == "debit" else (b, a)
    _link(debit.id, credit.id, "manual")


def _own_row(scope: _Scope, txn_id) -> Row:
    rows = scope.rows(f"{_SELECT} WHERE t.user_id = $1 AND t.id = $2", [scope.user_id, txn_id])
    if not rows:
        raise ApiError(404, "Not found")
    return rows[0]


@transaction.atomic
def set_transfer_flag(user_id, txn_id, is_transfer: bool):
    """True: single-sided transfer. False: release it and its partner; detection leaves them alone."""
    _release([_own_row(_Scope(user_id), txn_id)])
    query(
        """UPDATE transactions SET is_transfer = $3, transfer_pair_id = NULL, transfer_source = 'manual'
           WHERE user_id = $1 AND id = $2""",
        [user_id, txn_id, is_transfer],
    )


def link_candidates(user_id, txn_id) -> list:
    """Unlinked rows of equal amount and opposite direction within 7 days."""
    scope = _Scope(user_id)
    me = _own_row(scope, txn_id)
    params = [
        user_id,
        "credit" if me.direction == "debit" else "debit",
        me.amount,
        me.booked_at,
        me.account_id,
        txn_id,
    ]
    visible = "t.user_id = $1"
    if me.shared:
        params.append(scope.household_id)
        visible = f"""(t.user_id = $1
            OR (t.is_personal = false AND t.account_id IN ({shared_accounts_sql("$7")})))"""
    diff = days_diff_expr("t.booked_at", "$4")
    rows = scope.rows(
        f"""{_SELECT}
            WHERE {visible} AND t.direction = $2 AND t.amount = $3 AND t.account_id <> $5 AND t.id <> $6
              AND t.transfer_pair_id IS NULL
              AND {diff} <= 7
            ORDER BY {diff}, t.booked_at""",
        params,
    )
    return [{**_view(r), "days": days_between(r.booked_at, me.booked_at)} for r in rows]


@transaction.atomic
def pair_merchant_group(user_id, merchant_key, direction, mark_all: bool) -> dict:
    """Review by merchant: optionally flag every row of the group, then link the confident pairs."""
    group = query(
        """SELECT id, is_transfer OR transfer_source IS NULL AS pairable FROM transactions
           WHERE user_id = $1 AND direction = $3 AND (needs_review = true OR category_id IS NULL)
             AND COALESCE(merchant_key, '') = $2 AND transfer_pair_id IS NULL""",
        [user_id, merchant_key, direction],
    ).rows
    eligible = {r["id"] for r in group if mark_all or r["pairable"]}
    if mark_all and eligible:
        params = [user_id]
        ids_sql = in_clause(eligible, params)
        query(
            f"""UPDATE transactions SET is_transfer = true, transfer_source = 'manual', needs_review = false
                WHERE user_id = $1 AND id IN {ids_sql}""",
            params,
        )
    pairs = [
        e
        for e in detect_pairs(_Scope(user_id).pool(), edge_ok=same_user)
        if e.debit.id in eligible or e.credit.id in eligible
    ]
    for e in pairs:
        _link(e.debit.id, e.credit.id, "manual")
    return {
        "total": len(group),
        "marked": len(eligible) if mark_all else 0,
        "linked": sum((e.debit.id in eligible) + (e.credit.id in eligible) for e in pairs),
        "pairs": len(pairs),
    }

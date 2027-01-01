"""Household rules without database access: consent, invites, net worth, budget status."""

import re
import secrets
from datetime import datetime, timedelta, timezone

from ..http import ApiError
from ..jscompat import js_round, num

MAX_MEMBERS = 6
INVITE_TTL = timedelta(days=7)

# No 0/O/1/I/L, so codes can be read out loud or typed from a screenshot.
_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
_CODE_LENGTH = 8


def generate_invite_code() -> str:
    return "".join(secrets.choice(_CODE_ALPHABET) for _ in range(_CODE_LENGTH))


def normalize_invite_code(text):
    """Stored form (upper case, no spaces or dashes), or None when it cannot be a code."""
    code = re.sub(r"[\s-]+", "", str(text or "").upper())
    valid = len(code) == _CODE_LENGTH and all(ch in _CODE_ALPHABET for ch in code)
    return code if valid else None


def format_invite_code(code: str) -> str:
    return f"{code[:4]}-{code[4:]}" if len(code) == _CODE_LENGTH else code


def invite_status(invite, now=None) -> str:
    if invite["revoked"]:
        return "revoked"
    if invite["used_by"] or invite["used_at"]:
        return "used"
    return "expired" if invite["expires_at"] <= (now or datetime.now(timezone.utc)) else "active"


_INVITE_PROBLEMS = {
    "revoked": "This invite was revoked by the household owner.",
    "used": "This invite code has already been used.",
    "expired": "This invite code has expired. Ask the owner for a new one.",
}


def assert_redeemable(invite, now=None):
    if not invite:
        raise ApiError(404, "Invite code not found. Check the code and try again.")
    status = invite_status(invite, now)
    if status != "active":
        raise ApiError(410, _INVITE_PROBLEMS[status])


def assert_can_add_member(count, maximum=MAX_MEMBERS):
    if count >= maximum:
        raise ApiError(409, f"This household already has the maximum of {maximum} members.")


def resolve_share_update(data: dict, membership):
    """(share, household_id) for an account create/update, or None when sharing is not touched.

    The household always comes from the caller's own membership, never from client input.
    """
    requested = data.get("householdId")
    if "shareWithHousehold" not in data:
        if "householdId" not in data:
            return None
        raise ApiError(400, "Use shareWithHousehold to share or unshare an account.")
    if not data["shareWithHousehold"]:
        if requested:
            raise ApiError(400, "An unshared account cannot belong to a household.")
        return False, None
    if not membership:
        raise ApiError(409, "Create or join a household before sharing an account.")
    if requested and requested != membership.household_id:
        raise ApiError(403, "You can only share accounts with your own household.")
    return True, membership.household_id


def shared_accounts_sql(param="$1") -> str:
    """THE consent rule, in one place: ids of the accounts visible in household views.

    Visible means share_with_household is on, household_id is this household, and the account's owner
    is a current member. Every household query must restrict accounts with this subquery.
    """
    if not re.fullmatch(r"\$\d+", param):
        raise ValueError("param must look like $1")
    return f"""SELECT sa.id FROM financial_accounts sa
        JOIN household_members sm ON sm.household_id = sa.household_id AND sm.user_id = sa.user_id
        WHERE sa.household_id = {param} AND sa.share_with_household = true"""


def household_transactions_sql(param="$1") -> str:
    """Transactions of merged household views: shared accounts only, without personal rows and transfers.

    Rows present in several accounts of one joint group count once. Repeats inside one account carry an
    occurrence number, so genuine repeats are kept. Accounts outside a joint group are untouched.
    """
    return f"""SELECT x.* FROM (
      SELECT t.*, a.joint_group_id,
        CASE WHEN a.joint_group_id IS NULL THEN true ELSE
          t.account_id = MIN(t.account_id) OVER (
            PARTITION BY a.joint_group_id, t.booked_at, t.amount, t.direction,
                         COALESCE(NULLIF(t.merchant_key, ''), lower(t.payee), ''), t.occ)
        END AS keep
      FROM (
        SELECT t0.*, row_number() OVER (
          PARTITION BY t0.account_id, t0.booked_at, t0.amount, t0.direction,
                       COALESCE(NULLIF(t0.merchant_key, ''), lower(t0.payee), '')
          ORDER BY t0.created_at, t0.id) AS occ
        FROM transactions t0
        WHERE t0.account_id IN ({shared_accounts_sql(param)})
          AND t0.is_personal = false AND t0.is_transfer = false
      ) t
      JOIN financial_accounts a ON a.id = t.account_id
    ) x WHERE x.keep"""


def dedupe_joint_net_worth(rows):
    """Keep one account per joint group: the one with the most recent balance (then lowest id)."""
    best = {}
    for r in rows:
        group = r["joint_group_id"]
        if not group:
            continue
        cur = best.get(group)
        day = r["snapshot_date"] or ""
        cur_day = (cur["snapshot_date"] or "") if cur else ""
        if cur is None or day > cur_day or (day == cur_day and r["account_id"] < cur["account_id"]):
            best[group] = r
    return [r for r in rows if not r["joint_group_id"] or best[r["joint_group_id"]] is r]


def build_net_worth(rows) -> dict:
    """Holdings are assets. The latest balance is an asset, or a liability on liability accounts."""
    accounts, members = [], {}
    for r in rows:
        balance = r["snapshot_balance"]
        balance = None if balance is None else float(balance)
        liability = r["purpose"] == "liability"
        assets = num(r["holdings_value"]) + (0 if liability else balance or 0)
        liabilities = abs(balance or 0) if liability else 0
        member = {"memberId": r["user_id"], "memberName": r["display_name"]}
        accounts.append(
            {
                "accountId": r["account_id"],
                "accountName": r["account_name"],
                "kind": r["kind"],
                "purpose": r["purpose"],
                **member,
                "holdingsValue": num(r["holdings_value"]),
                "balance": balance,
                "balanceAsOf": r["snapshot_date"],
                "assets": assets,
                "liabilities": liabilities,
                "netWorth": assets - liabilities,
            }
        )
        m = members.setdefault(
            r["user_id"], {**member, "assets": 0, "liabilities": 0, "accountCount": 0}
        )
        m["assets"] += assets
        m["liabilities"] += liabilities
        m["accountCount"] += 1
    assets = sum(a["assets"] for a in accounts)
    liabilities = sum(a["liabilities"] for a in accounts)
    return {
        "assets": assets,
        "liabilities": liabilities,
        "netWorth": assets - liabilities,
        "accountCount": len(accounts),
        "members": [{**m, "netWorth": m["assets"] - m["liabilities"]} for m in members.values()],
        "accounts": accounts,
    }


def budget_status(limit: float, spent: float) -> dict:
    ratio = spent / limit if limit > 0 else 0
    return {
        "limitAmount": limit,
        "spent": spent,
        "remaining": max(0, limit - spent),
        "percentUsed": js_round(ratio * 100),
        "alert": "over" if ratio >= 1 else "warning" if ratio >= 0.8 else None,
    }

"""Household membership, invites and ownership."""

from dataclasses import dataclass
from datetime import datetime, timezone

from django.db import IntegrityError, transaction

from ..db import for_update_sql, query, utc_now
from ..http import ApiError
from .household_core import (
    INVITE_TTL,
    MAX_MEMBERS,
    assert_can_add_member,
    assert_redeemable,
    format_invite_code,
    generate_invite_code,
    invite_status,
    normalize_invite_code,
    shared_accounts_sql,
)


@dataclass(frozen=True)
class Membership:
    household_id: str
    role: str
    name: str
    owner_user_id: str


def get_membership(user_id):
    row = query(
        """SELECT m.household_id, m.role, h.name, h.owner_user_id
           FROM household_members m JOIN households h ON h.id = m.household_id
           WHERE m.user_id = $1""",
        [user_id],
    ).first
    return Membership(**row) if row else None


def require_membership(user_id) -> Membership:
    m = get_membership(user_id)
    if not m:
        raise ApiError(404, "You are not in a household.")
    return m


def require_owner(user_id) -> Membership:
    m = require_membership(user_id)
    if m.role != "owner":
        raise ApiError(403, "Only the household owner can do this.")
    return m


def _clear_sharing(user_id):
    """Stop sharing every account of this user (leave, removal, delete)."""
    query(
        """UPDATE financial_accounts SET share_with_household = false, household_id = NULL
           WHERE user_id = $1 AND (share_with_household = true OR household_id IS NOT NULL)""",
        [user_id],
    )


def _lock(household_id):
    sql = for_update_sql()
    if sql:
        query(f"SELECT id FROM households WHERE id = $1{sql}", [household_id])


def _member_count(household_id) -> int:
    return query(
        "SELECT COUNT(*) AS n FROM household_members WHERE household_id = $1", [household_id]
    ).first["n"]


def create_household(user_id, name):
    try:
        with transaction.atomic():
            if get_membership(user_id):
                raise ApiError(
                    409, "You are already in a household. Leave it before creating another."
                )
            household = query(
                "INSERT INTO households (name, owner_user_id) VALUES ($1, $2) RETURNING id",
                [name.strip(), user_id],
            ).first
            query(
                "INSERT INTO household_members (household_id, user_id, role) VALUES ($1, $2, 'owner')",
                [household["id"], user_id],
            )
    except IntegrityError:
        raise ApiError(409, "You are already in a household.")


def overview(user_id):
    """My household with member names, roles and shared-account COUNTS only."""
    m = get_membership(user_id)
    if not m:
        return None
    members = query(
        f"""SELECT m.user_id, m.role, m.joined_at, u.display_name,
              (SELECT COUNT(*) FROM financial_accounts a
                WHERE a.id IN ({shared_accounts_sql("$1")}) AND a.user_id = m.user_id) AS shared_accounts
            FROM household_members m JOIN users u ON u.id = m.user_id
            WHERE m.household_id = $1
            ORDER BY (m.role = 'owner') DESC, m.joined_at, u.display_name""",
        [m.household_id],
    ).rows
    created = query("SELECT created_at FROM households WHERE id = $1", [m.household_id]).first
    return {
        "id": m.household_id,
        "name": m.name,
        "role": m.role,
        "ownerUserId": m.owner_user_id,
        "createdAt": created["created_at"] if created else None,
        "maxMembers": MAX_MEMBERS,
        "memberCount": len(members),
        "sharedAccountCount": sum(r["shared_accounts"] for r in members),
        "members": [
            {
                "userId": r["user_id"],
                "displayName": r["display_name"],
                "role": r["role"],
                "joinedAt": r["joined_at"],
                "sharedAccountCount": r["shared_accounts"],
                "isYou": r["user_id"] == user_id,
            }
            for r in members
        ],
    }


def _invite(row) -> dict:
    return {
        "id": row["id"],
        "code": format_invite_code(row["code"]),
        "inviteeEmail": row["invitee_email"],
        "createdAt": row["created_at"],
        "expiresAt": row["expires_at"],
        "status": invite_status(row),
        "usedByName": row.get("used_by_name"),
        "usedAt": row["used_at"],
    }


@transaction.atomic
def create_invite(user_id, invitee_email):
    m = require_owner(user_id)
    _lock(m.household_id)
    members = _member_count(m.household_id)
    assert_can_add_member(members)
    active = query(
        """SELECT COUNT(*) AS n FROM household_invites
           WHERE household_id = $1 AND NOT revoked AND used_by IS NULL AND expires_at > $2""",
        [m.household_id, utc_now()],
    ).first["n"]
    free = MAX_MEMBERS - members
    if active >= free:
        raise ApiError(
            409,
            f"You already have {active} active invite(s) for the {free} free seat(s). "
            "Revoke one to create another.",
        )
    for _ in range(5):
        row = query(
            """INSERT INTO household_invites (household_id, code, created_by, invitee_email, expires_at)
               VALUES ($1, $2, $3, $4, $5)
               ON CONFLICT (code) DO NOTHING
               RETURNING id, code, invitee_email, created_at, expires_at, used_by, used_at, revoked""",
            [
                m.household_id,
                generate_invite_code(),
                user_id,
                (invitee_email or "").strip() or None,
                datetime.now(timezone.utc) + INVITE_TTL,
            ],
        ).first
        if row:
            return _invite(row)
    raise ApiError(500, "Could not generate an invite code. Try again.")


def list_invites(user_id):
    m = require_owner(user_id)
    rows = query(
        """SELECT i.id, i.code, i.invitee_email, i.created_at, i.expires_at, i.used_by, i.used_at,
                  i.revoked, u.display_name AS used_by_name
           FROM household_invites i LEFT JOIN users u ON u.id = i.used_by
           WHERE i.household_id = $1
           ORDER BY i.created_at DESC LIMIT 50""",
        [m.household_id],
    ).rows
    return [_invite(r) for r in rows]


def revoke_invite(user_id, invite_id):
    m = require_owner(user_id)
    done = query(
        """UPDATE household_invites SET revoked = true
           WHERE id = $1 AND household_id = $2 AND used_by IS NULL""",
        [invite_id, m.household_id],
    )
    if not done.rowcount:
        raise ApiError(404, "Invite not found or already used.")


def join_household(user_id, raw_code):
    code = normalize_invite_code(raw_code)
    if not code:
        assert_redeemable(None)
    try:
        with transaction.atomic():
            if get_membership(user_id):
                raise ApiError(409, "You are already in a household. Leave it before joining another.")
            invite = query(
                f"""SELECT id, household_id, expires_at, used_by, used_at, revoked
                    FROM household_invites WHERE code = $1{for_update_sql()}""",
                [code],
            ).first
            assert_redeemable(invite)
            _lock(invite["household_id"])
            assert_can_add_member(_member_count(invite["household_id"]))
            query(
                "INSERT INTO household_members (household_id, user_id, role) VALUES ($1, $2, 'member')",
                [invite["household_id"], user_id],
            )
            query(
                "UPDATE household_invites SET used_by = $2, used_at = $3 WHERE id = $1",
                [invite["id"], user_id, utc_now()],
            )
    except IntegrityError:
        raise ApiError(409, "You are already in a household.")


@transaction.atomic
def leave_household(user_id):
    m = require_membership(user_id)
    if m.role == "owner":
        raise ApiError(
            409,
            "The owner cannot leave. Transfer ownership to another member, or remove everyone and "
            "delete the household.",
        )
    query(
        "DELETE FROM household_members WHERE household_id = $1 AND user_id = $2",
        [m.household_id, user_id],
    )
    _clear_sharing(user_id)


@transaction.atomic
def remove_member(owner_id, target_id):
    m = require_owner(owner_id)
    if target_id == owner_id:
        raise ApiError(400, "You cannot remove yourself. Delete the household instead.")
    removed = query(
        "DELETE FROM household_members WHERE household_id = $1 AND user_id = $2",
        [m.household_id, target_id],
    )
    if not removed.rowcount:
        raise ApiError(404, "That person is not a member of your household.")
    _clear_sharing(target_id)


@transaction.atomic
def transfer_ownership(owner_id, target_id):
    m = require_owner(owner_id)
    if target_id == owner_id:
        raise ApiError(400, "You already own this household.")
    if not query(
        "SELECT 1 FROM household_members WHERE household_id = $1 AND user_id = $2",
        [m.household_id, target_id],
    ).first:
        raise ApiError(404, "That person is not a member of your household.")
    query("UPDATE households SET owner_user_id = $2 WHERE id = $1", [m.household_id, target_id])
    query(
        """UPDATE household_members SET role = CASE WHEN user_id = $2 THEN 'owner' ELSE 'member' END
           WHERE household_id = $1""",
        [m.household_id, target_id],
    )


@transaction.atomic
def delete_household(owner_id):
    m = require_owner(owner_id)
    _lock(m.household_id)
    if _member_count(m.household_id) > 1:
        raise ApiError(
            409,
            "Remove the other members (or transfer ownership) before deleting the household.",
        )
    _clear_sharing(owner_id)
    query("DELETE FROM households WHERE id = $1", [m.household_id])

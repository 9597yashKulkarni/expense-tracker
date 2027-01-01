import uuid

from django.db import transaction
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..db import in_clause, query
from ..fields import Bool, Choice, Day, Id, Num, Str, parse
from ..http import ApiError
from ..models import BalanceSnapshot, FinancialAccount
from ..services.balances import record_manual_balance
from ..services.household import get_membership
from ..services.household_core import resolve_share_update, shared_accounts_sql
from .base import ACCOUNT_KINDS, ACCOUNT_PURPOSES, path_id

MAX_BALANCE = 9999999999999


class AccountInput(serializers.Serializer):
    name = Str(min_length=1, max_length=120)
    kind = Choice(ACCOUNT_KINDS)
    purpose = Choice(ACCOUNT_PURPOSES, default="expense")
    institution = Str(max_length=120, required=False)
    shareWithHousehold = Bool(required=False)
    householdId = Id(required=False, allow_null=True)
    defaultPersonal = Bool(required=False)


class LinkInput(serializers.Serializer):
    withAccountId = Id()


class BalanceInput(serializers.Serializer):
    asOf = Day()
    balance = Num(ge=-MAX_BALANCE, le=MAX_BALANCE)


def _wire(a: FinancialAccount) -> dict:
    return {
        "id": a.id,
        "name": a.name,
        "kind": a.kind,
        "purpose": a.purpose,
        "institution": a.institution,
        "currency": a.currency,
        "shareWithHousehold": a.share_with_household,
        "householdId": a.household_id,
        "jointGroupId": a.joint_group_id,
        "defaultPersonal": a.default_personal,
        "createdAt": a.created_at,
    }


def _own(request, account_id) -> FinancialAccount:
    account = FinancialAccount.objects.filter(
        id=path_id(account_id, "Account not found"), user_id=request.user.id
    ).first()
    if not account:
        raise ApiError(404, "Account not found")
    return account


def _changes(d: dict, user_id) -> dict:
    """Column values for the fields present in the request."""
    out = {}
    if "name" in d:
        out["name"] = d["name"].strip()
    for field in ("kind", "purpose"):
        if field in d:
            out[field] = d[field]
    if "institution" in d:
        out["institution"] = d["institution"].strip() or None
    if "defaultPersonal" in d:
        out["default_personal"] = d["defaultPersonal"]
    share = resolve_share_update(d, get_membership(user_id))
    if share:
        out["share_with_household"], out["household_id"] = share
    return out


class Accounts(APIView):
    def get(self, request):
        rows = FinancialAccount.objects.filter(user_id=request.user.id).order_by("purpose", "name")
        return Response([_wire(a) for a in rows])

    def post(self, request):
        d = parse(AccountInput, request.data)
        account = FinancialAccount.objects.create(
            user_id=request.user.id, **_changes(d, request.user.id)
        )
        return Response(_wire(account), status=201)


class AccountDetail(APIView):
    def patch(self, request, id):
        changes = _changes(parse(AccountInput, request.data, partial=True), request.user.id)
        if not changes:
            raise ApiError(400, "No fields to update")
        account = _own(request, id)
        for column, value in changes.items():
            setattr(account, column, value)
        account.save(update_fields=list(changes))
        return Response(_wire(account))


class JointCandidates(APIView):
    """Household members' shared expense accounts that can be linked as the same joint account."""

    def get(self, request):
        membership = get_membership(request.user.id)
        if not membership:
            return Response([])
        rows = query(
            f"""SELECT a.id, a.name, a.institution, a.joint_group_id, u.display_name
                FROM financial_accounts a JOIN users u ON u.id = a.user_id
                WHERE a.id IN ({shared_accounts_sql("$1")}) AND a.user_id <> $2 AND a.purpose = 'expense'
                ORDER BY u.display_name, a.name""",
            [membership.household_id, request.user.id],
        ).rows
        return Response(
            [
                {
                    "id": r["id"],
                    "name": r["name"],
                    "institution": r["institution"],
                    "jointGroupId": r["joint_group_id"],
                    "memberName": r["display_name"],
                }
                for r in rows
            ]
        )


class LinkJoint(APIView):
    @transaction.atomic
    def post(self, request, id):
        other = parse(LinkInput, request.data)["withAccountId"]
        mine_id = path_id(id, "Account not found")
        membership = get_membership(request.user.id)
        if not membership:
            raise ApiError(409, "Join a household before linking a joint account.")
        if other == mine_id:
            raise ApiError(400, "Pick a different account.")
        rows = query(
            f"""SELECT a.id, a.user_id, a.joint_group_id FROM financial_accounts a
                WHERE a.id IN ($2, $3) AND a.id IN ({shared_accounts_sql("$1")})""",
            [membership.household_id, mine_id, other],
        ).rows
        shared = {r["id"]: r for r in rows}
        mine, partner = shared.get(mine_id), shared.get(other)
        if not mine or mine["user_id"] != request.user.id:
            raise ApiError(409, "Share your account with the household before linking it as joint.")
        if not partner or partner["user_id"] == request.user.id:
            raise ApiError(409, "Choose a household member's shared account to link with.")
        groups = [g for g in (partner["joint_group_id"], mine["joint_group_id"]) if g]
        group = groups[0] if groups else str(uuid.uuid4())
        other_groups = [g for g in groups if g != group]
        params = [group, mine_id, other]
        extra_sql = f" OR joint_group_id IN {in_clause(other_groups, params)}" if other_groups else ""
        query(
            f"UPDATE financial_accounts SET joint_group_id = $1 WHERE id IN ($2, $3){extra_sql}",
            params,
        )
        return Response({"jointGroupId": group})

    @transaction.atomic
    def delete(self, request, id):
        account = _own(request, id)
        account.joint_group_id = None
        account.save(update_fields=["joint_group_id"])
        # A group of one is no longer a joint account.
        query(
            """UPDATE financial_accounts SET joint_group_id = NULL
               WHERE joint_group_id IN (
                 SELECT joint_group_id FROM financial_accounts WHERE joint_group_id IS NOT NULL
                 GROUP BY joint_group_id HAVING COUNT(*) < 2)"""
        )
        return Response(status=204)


class AccountBalances(APIView):
    def get(self, request, id):
        rows = BalanceSnapshot.objects.filter(account=_own(request, id)).order_by("-as_of_date")
        return Response(
            [{"asOf": r.as_of_date, "balance": r.balance_inr, "source": r.source} for r in rows]
        )

    def post(self, request, id):
        account = _own(request, id)
        d = parse(BalanceInput, request.data)
        record_manual_balance(request.user.id, account.id, d["asOf"], d["balance"])
        return Response({"ok": True, **d, "source": "manual"}, status=201)

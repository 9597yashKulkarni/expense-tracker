from django.core.validators import EmailValidator
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..fields import Id, Month, Num, Str, parse_first_message
from ..http import ApiError
from ..services import household, household_views
from ..services.period import resolve_period
from .base import body, int_param, path_id
from .budgets import month_param


class NameInput(serializers.Serializer):
    name = Str(
        trim_whitespace=True,
        max_length=80,
        error_messages={"blank": "Give the household a name"},
        allow_blank=False,
    )


class CodeInput(serializers.Serializer):
    code = Str(max_length=40, allow_blank=False, error_messages={"blank": "Enter the invite code"})


class OwnerInput(serializers.Serializer):
    userId = Id()


class InviteInput(serializers.Serializer):
    inviteeEmail = Str(
        trim_whitespace=True,
        max_length=320,
        required=False,
        allow_blank=True,
        validators=[EmailValidator("Invalid email")],
    )


class BudgetInput(serializers.Serializer):
    categorySlug = Str(min_length=1, max_length=80)
    month = Month(message="month must be YYYY-MM")
    limitAmount = Num(gt=0, gt_message="The limit must be more than zero")


def _overview(request, status=200):
    return Response({"household": household.overview(request.user.id)}, status=status)


class HouseholdRoot(APIView):
    def get(self, request):
        return _overview(request)

    def post(self, request):
        d = parse_first_message(NameInput, request.data)
        household.create_household(request.user.id, d["name"])
        return _overview(request, 201)

    def delete(self, request):
        household.delete_household(request.user.id)
        return Response({"ok": True})


class Join(APIView):
    def post(self, request):
        d = parse_first_message(CodeInput, request.data)
        household.join_household(request.user.id, d["code"])
        return _overview(request)


class Leave(APIView):
    def post(self, request):
        household.leave_household(request.user.id)
        return Response({"ok": True})


class Member(APIView):
    def delete(self, request, id):
        household.remove_member(request.user.id, path_id(id, "Invalid id", 400))
        return Response({"ok": True})


class Owner(APIView):
    def post(self, request):
        d = parse_first_message(OwnerInput, request.data)
        household.transfer_ownership(request.user.id, d["userId"])
        return _overview(request)


class Invites(APIView):
    def get(self, request):
        return Response(household.list_invites(request.user.id))

    def post(self, request):
        d = parse_first_message(InviteInput, body(request))
        invite = household.create_invite(request.user.id, d.get("inviteeEmail"))
        return Response(invite, status=201)


class Invite(APIView):
    def delete(self, request, id):
        household.revoke_invite(request.user.id, path_id(id, "Invalid id", 400))
        return Response({"ok": True})


class Summary(APIView):
    def get(self, request):
        m = household.require_membership(request.user.id)
        period = resolve_period(request.query_params)
        return Response(household_views.summary(m.household_id, period))


class Transactions(APIView):
    def get(self, request):
        m = household.require_membership(request.user.id)
        q = request.query_params
        member = q.get("memberId")
        total, items = household_views.transactions(
            m.household_id,
            resolve_period(q, None),
            limit=int_param(request, "limit", 50, 1, 500),
            offset=int_param(request, "offset", 0, 0),
            member_id=path_id(member, "Invalid id", 400) if member else None,
            category=(q.get("categorySlug") or q.get("categoryName") or "")[:80],
        )
        return Response(items, headers={"X-Total-Count": str(total)})


class NetWorth(APIView):
    def get(self, request):
        m = household.require_membership(request.user.id)
        return Response(household_views.net_worth(m.household_id))


class Budgets(APIView):
    """Any member reads; only the owner writes."""

    def get(self, request):
        m = household.require_membership(request.user.id)
        return Response(household_views.budgets(m.household_id, month_param(request)))

    def put(self, request):
        m = household.require_owner(request.user.id)
        d = parse_first_message(BudgetInput, request.data)
        household_views.set_budget(m.household_id, d["categorySlug"], d["month"], d["limitAmount"])
        return Response({"ok": True})

    def delete(self, request):
        m = household.require_owner(request.user.id)
        slug = request.query_params.get("categorySlug")
        if not slug:
            raise ApiError(400, "Query categorySlug required")
        household_views.delete_budget(m.household_id, slug, month_param(request))
        return Response({"ok": True})

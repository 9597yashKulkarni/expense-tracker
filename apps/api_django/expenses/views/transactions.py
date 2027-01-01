import logging

from django.db import DatabaseError, transaction
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..db import contains_ci_expr, query
from ..fields import Bool, Choice, Day, Id, Num, Str, is_uuid, parse
from ..http import ApiError
from ..jscompat import js_round
from ..models import Category, CategoryRule, FinancialAccount, Transaction
from ..services import transfers
from ..services.categories import assert_category_fits
from ..services.categorize import Categorizer
from ..services.household_core import shared_accounts_sql
from ..services.merchant import is_usable_key, merchant_key, merchant_label
from ..services.period import period_clause, resolve_period
from ..services.transactions import clean, insert_transaction
from .base import DIRECTIONS, int_param, path_id

log = logging.getLogger("expenses")

SOURCES = ["manual", "paste", "sms", "email", "statement", "import"]
RULE_PRIORITY = 10
REVIEW_REASON = (
    "Imported without a budget category — pick one so spend charts and budgets stay accurate."
)


class TransactionInput(serializers.Serializer):
    accountId = Id()
    categoryId = Id(required=False, allow_null=True)
    bookedAt = Day()
    amount = Num(gt=0)
    direction = Choice(DIRECTIONS)
    payee = Str(max_length=200, required=False)
    note = Str(max_length=500, required=False)
    source = Choice(SOURCES, required=False)
    rawText = Str(max_length=4000, required=False)


class CategoryChoice(serializers.Serializer):
    categoryId = Id(allow_null=True)
    createRule = Bool(required=False)
    matchValue = Str(max_length=200, required=False)
    applyToSimilar = Bool(required=False)


class PersonalInput(serializers.Serializer):
    isPersonal = Bool()
    applyToMerchant = Bool(required=False)


class GroupInput(serializers.Serializer):
    merchantKey = Str(max_length=200)
    direction = Choice(DIRECTIONS)


class GroupCategoryInput(GroupInput):
    categoryId = Id()
    createRule = Bool(default=True)


class PairInput(serializers.Serializer):
    txnIdA = Id()
    txnIdB = Id()


class TransferInput(serializers.Serializer):
    isTransfer = Bool()


def _select(household_param: str) -> str:
    """Rows with names, plus the linked transfer partner when the user may see it: their own row, or a
    non-personal row in a household-shared account."""
    partner_where = (
        f"t.transfer_pair_id IS NOT NULL AND p.transfer_pair_id = t.transfer_pair_id AND p.id <> t.id "
        f"AND (p.user_id = t.user_id "
        f"OR (p.is_personal = false AND p.account_id IN ({shared_accounts_sql(household_param)})))"
    )
    return f"""SELECT t.id, t.user_id, t.account_id, t.category_id, t.booked_at, t.amount, t.direction,
            t.payee, t.note, t.source, t.needs_review, t.created_at,
            t.is_transfer, t.transfer_pair_id, t.transfer_source, t.is_personal,
            c.name AS category_name, c.icon AS category_icon, a.name AS account_name,
            (SELECT pa.name FROM transactions p
              JOIN financial_accounts pa ON pa.id = p.account_id
              WHERE {partner_where} LIMIT 1) AS partner_account,
            (SELECT p.booked_at FROM transactions p
              WHERE {partner_where} LIMIT 1) AS partner_booked_at,
            (SELECT pu.display_name FROM transactions p
              JOIN users pu ON pu.id = p.user_id
              WHERE {partner_where} LIMIT 1) AS partner_owner,
            (SELECT p.user_id FROM transactions p
              WHERE {partner_where} LIMIT 1) AS partner_user_id
        FROM transactions t
        LEFT JOIN categories c ON c.id = t.category_id
        JOIN financial_accounts a ON a.id = t.account_id"""


def _wire(r: dict) -> dict:
    partner = None
    if r["partner_account"]:
        partner = {
            "accountName": r["partner_account"],
            "bookedAt": r["partner_booked_at"],
            "ownerName": None if r["partner_user_id"] == r["user_id"] else r["partner_owner"],
        }
    return {
        "id": r["id"],
        "userId": r["user_id"],
        "accountId": r["account_id"],
        "accountName": r["account_name"],
        "categoryId": r["category_id"],
        "categoryName": r["category_name"],
        "categoryIcon": r["category_icon"],
        "bookedAt": r["booked_at"],
        "amount": r["amount"],
        "direction": r["direction"],
        "payee": r["payee"],
        "note": r["note"],
        "source": r["source"],
        "isPersonal": r["is_personal"],
        "needsReview": r["needs_review"],
        "reviewReason": REVIEW_REASON if r["needs_review"] else None,
        "createdAt": r["created_at"],
        "isTransfer": r["is_transfer"],
        "transferPairId": r["transfer_pair_id"],
        "transferSource": r["transfer_source"],
        "transferPartner": partner,
    }


def _fetch(user_id, txn_id) -> dict:
    household = transfers.household_id_of(user_id)
    return _wire(
        query(
            f"{_select('$3')} WHERE t.user_id = $1 AND t.id = $2", [user_id, txn_id, household]
        ).first
    )


def _own(request, txn_id) -> Transaction:
    txn = Transaction.objects.filter(id=path_id(txn_id), user_id=request.user.id).first()
    if not txn:
        raise ApiError(404, "Not found")
    return txn


def _assert_own_account(user_id, account_id):
    if not FinancialAccount.objects.filter(id=account_id, user_id=user_id).exists():
        raise ApiError(400, "Invalid account")


def _key_of(txn: Transaction) -> str:
    if txn.merchant_key is not None:
        return txn.merchant_key
    return merchant_key(txn.payee, txn.raw_text)


class Transactions(APIView):
    def get(self, request):
        q = request.query_params
        limit = int_param(request, "limit", 200, 1, 500)
        offset = int_param(request, "offset", 0, 0)
        params = [request.user.id]
        where = "t.user_id = $1"
        if q.get("needsReview") == "true":
            where += " AND t.needs_review = true"
        where += period_clause(resolve_period(q, None), "t.booked_at", params)
        for name, column in (("categoryId", "category_id"), ("accountId", "account_id")):
            if is_uuid(q.get(name)):
                params.append(q[name])
                where += f" AND t.{column} = ${len(params)}"
        if q.get("isTransfer") in ("true", "false"):
            where += f" AND t.is_transfer = {q['isTransfer']}"
        total = query(f"SELECT COUNT(*) AS n FROM transactions t WHERE {where}", params).first["n"]
        params += [transfers.household_id_of(request.user.id), limit, offset]
        n = len(params)
        rows = query(
            f"""{_select(f"${n - 2}")} WHERE {where}
                ORDER BY t.booked_at DESC, t.created_at DESC, t.id
                LIMIT ${n - 1} OFFSET ${n}""",
            params,
        ).rows
        return Response([_wire(r) for r in rows], headers={"X-Total-Count": str(total)})

    @transaction.atomic
    def post(self, request):
        d = parse(TransactionInput, request.data)
        user_id = request.user.id
        _assert_own_account(user_id, d["accountId"])
        assert_category_fits(user_id, d.get("categoryId"), d["direction"])
        result = insert_transaction(
            user_id,
            d["accountId"],
            d,
            category_id=d.get("categoryId"),
            source=d.get("source", "manual"),
        )
        if not result.id:
            raise ApiError(409, "Duplicate transaction")
        return Response(_fetch(user_id, result.id), status=201)


class TransactionDetail(APIView):
    @transaction.atomic
    def patch(self, request, id):
        d = parse(TransactionInput, request.data, partial=True)
        txn = _own(request, id)
        user_id = request.user.id
        if "accountId" in d:
            _assert_own_account(user_id, d["accountId"])
            txn.account_id = d["accountId"]
        txn.booked_at = d.get("bookedAt", txn.booked_at)
        txn.amount = d.get("amount", txn.amount)
        txn.direction = d.get("direction", txn.direction)
        if "payee" in d:
            txn.payee = clean(d["payee"])
        if "note" in d:
            txn.note = clean(d["note"])
        if "categoryId" in d:
            txn.category_id = d["categoryId"]
        elif d.get("payee") or d.get("note"):
            txn.category_id = (
                Categorizer(user_id)
                .resolve(
                    payee=txn.payee, note=txn.note, raw_text=txn.raw_text, direction=txn.direction
                )
                .category_id
            )
        assert_category_fits(user_id, txn.category_id, txn.direction)
        txn.needs_review = not txn.category_id
        txn.merchant_key = merchant_key(txn.payee, txn.raw_text)
        txn.save()
        return Response(_fetch(user_id, txn.id))

    def delete(self, request, id):
        _own(request, id).delete()
        return Response({"ok": True})


class TransactionCategory(APIView):
    @transaction.atomic
    def patch(self, request, id):
        d = parse(CategoryChoice, request.data)
        txn = _own(request, id)
        user_id, category_id = request.user.id, d["categoryId"]
        assert_category_fits(user_id, category_id, txn.direction)
        key = _key_of(txn)
        txn.category_id, txn.needs_review, txn.merchant_key = category_id, not category_id, key
        txn.save(update_fields=["category_id", "needs_review", "merchant_key"])

        similar = 0
        if category_id and d.get("applyToSimilar", True) and is_usable_key(key):
            similar = Transaction.objects.filter(
                user_id=user_id, merchant_key=key, direction=txn.direction, category_id=None
            ).update(category_id=category_id, needs_review=False)
        needle = (d.get("matchValue") or txn.payee or "").strip()
        if category_id and d.get("createRule") and len(needle) >= 2:
            CategoryRule.objects.create(
                user_id=user_id,
                match_type="payee_contains",
                match_value=needle,
                category_id=category_id,
                priority=RULE_PRIORITY,
            )
        return Response({**_fetch(user_id, txn.id), "similarUpdated": similar})


class TransactionPersonal(APIView):
    """Personal rows stay out of household views; optionally for every row of the merchant."""

    @transaction.atomic
    def patch(self, request, id):
        d = parse(PersonalInput, request.data)
        txn = _own(request, id)
        user_id, personal = request.user.id, d["isPersonal"]
        key = _key_of(txn)
        txn.is_personal = personal
        txn.save(update_fields=["is_personal"])
        updated = 0
        if d.get("applyToMerchant") and is_usable_key(key):
            if personal:
                query(
                    """INSERT INTO personal_merchants (user_id, merchant_key) VALUES ($1, $2)
                       ON CONFLICT DO NOTHING""",
                    [user_id, key],
                )
            else:
                query(
                    "DELETE FROM personal_merchants WHERE user_id = $1 AND merchant_key = $2",
                    [user_id, key],
                )
            updated = Transaction.objects.filter(
                user_id=user_id, merchant_key=key, is_personal=not personal
            ).update(is_personal=personal)
        return Response({**_fetch(user_id, txn.id), "merchantUpdated": updated})


class TransactionTransfer(APIView):
    def patch(self, request, id):
        d = parse(TransferInput, request.data, error="Invalid request")
        txn_id = path_id(id, "Invalid request", 400)
        transfers.set_transfer_flag(request.user.id, txn_id, d["isTransfer"])
        return Response({"ok": True})


class LinkCandidates(APIView):
    def get(self, request, id):
        txn_id = path_id(id, "Invalid request", 400)
        return Response(transfers.link_candidates(request.user.id, txn_id))


class ReviewCount(APIView):
    def get(self, request):
        count = Transaction.objects.filter(
            user_id=request.user.id, needs_review=True, is_transfer=False
        ).count()
        return Response({"count": count})


class ReviewGroups(APIView):
    """Rows waiting for a category, grouped by merchant, with a suggestion for each group."""

    def get(self, request):
        user_id = request.user.id
        limit = int_param(request, "limit", 50, 1, 200)
        in_pair = self._transfer_matches(user_id)
        rows = query(
            f"""SELECT t.id, t.payee, t.note, t.raw_text, t.direction, CAST(t.amount AS DOUBLE PRECISION) AS amount, t.booked_at,
                       t.merchant_key,
                       CASE WHEN a.institution IS NULL OR a.institution = ''
                              OR {contains_ci_expr('a.name', 'a.institution')}
                            THEN a.name ELSE a.institution || ' ' || a.name END AS account_name
                FROM transactions t JOIN financial_accounts a ON a.id = t.account_id
                WHERE t.user_id = $1 AND (t.needs_review = true OR t.category_id IS NULL)
                  AND t.is_transfer = false
                ORDER BY t.booked_at DESC, t.created_at DESC""",
            [user_id],
        ).rows
        groups = {}
        for r in rows:
            key = r["merchant_key"] or merchant_key(r["payee"], r["raw_text"])
            groups.setdefault((key, r["direction"]), []).append(r)
        top = sorted(
            groups.items(), key=lambda g: (len(g[1]), sum(r["amount"] for r in g[1])), reverse=True
        )[:limit]

        categorizer = Categorizer(user_id, bulk=True)
        category_names = {
            str(i): name
            for i, name in Category.objects.filter(user_id=user_id).values_list("id", "name")
        }
        hints = transfers.load_name_hints(user_id)
        return Response(
            [
                self._group(key, direction, members, categorizer, category_names, hints, in_pair)
                for (key, direction), members in top
            ]
        )

    @staticmethod
    def _transfer_matches(user_id) -> set:
        """Ids of rows with a same-amount entry elsewhere. Failing here must not block the review."""
        try:
            transfers.run_transfer_detection(user_id)
            pairs = transfers.suggestions(user_id)["pairs"]
        except DatabaseError:
            log.exception("transfer detection failed")
            return set()
        return {side["id"] for p in pairs for side in (p["debit"], p["credit"]) if side["mine"]}

    @staticmethod
    def _group(key, direction, members, categorizer, category_names, hints, in_pair) -> dict:
        sample = members[0]
        total = js_round(sum(r["amount"] for r in members) * 100) / 100
        found = categorizer.resolve(
            payee=sample["payee"],
            note=sample["note"],
            raw_text=sample["raw_text"],
            direction=direction,
            key=key,
        )
        source = None
        if found.category_id:
            source = "heuristic" if found.source == "heuristic" else "history"
        hint = transfers.match_name_hint(sample["payee"], sample["note"], hints)
        matched = sum(r["id"] in in_pair for r in members)
        transfer_hint = None
        if hint:
            transfer_hint = {"name": hint.label, "kind": hint.kind}
        elif matched:
            text = f"{matched} of {len(members)} have a same-amount entry in another account"
            transfer_hint = {"name": text, "kind": "match"}
        return {
            "merchantKey": key,
            "label": merchant_label(key, sample["payee"]),
            "count": len(members),
            "totalDebit": total if direction == "debit" else 0,
            "totalCredit": total if direction == "credit" else 0,
            "direction": direction,
            "sample": {
                "payee": sample["payee"],
                "bookedAt": sample["booked_at"],
                "amount": sample["amount"],
                "accountName": sample["account_name"],
            },
            "accountNames": list(dict.fromkeys(r["account_name"] for r in members)),
            "suggestedCategoryId": found.category_id,
            "suggestedCategoryName": category_names.get(found.category_id),
            "transferHint": transfer_hint,
            "suggestionSource": source,
        }


class ReviewApply(APIView):
    """Give every open row of a merchant one category, and remember it as a rule."""

    @transaction.atomic
    def post(self, request):
        d = parse(GroupCategoryInput, request.data)
        user_id, key, category_id = request.user.id, d["merchantKey"], d["categoryId"]
        assert_category_fits(user_id, category_id, d["direction"])
        updated = query(
            """UPDATE transactions SET category_id = $4, needs_review = false
               WHERE user_id = $1 AND direction = $3 AND category_id IS NULL
                 AND COALESCE(merchant_key, '') = $2""",
            [user_id, key, d["direction"], category_id],
        ).rowcount
        if d["createRule"] and is_usable_key(key):
            rule = {"user_id": user_id, "category_id": category_id, "match_type": "payee_contains"}
            label = merchant_label(key)
            if not CategoryRule.objects.filter(**rule, match_value__iexact=label).exists():
                CategoryRule.objects.create(**rule, match_value=label, priority=RULE_PRIORITY)
        return Response({"updated": updated})


class ReviewTransfers(APIView):
    """mark-transfers flags the whole group; find-matches only links rows with a counterpart."""

    mark_all = False

    def post(self, request):
        d = parse(GroupInput, request.data)
        return Response(
            transfers.pair_merchant_group(
                request.user.id, d["merchantKey"], d["direction"], self.mark_all
            )
        )


class DetectTransfers(APIView):
    def post(self, request):
        return Response(transfers.run_transfer_detection(request.user.id))


class TransferSuggestions(APIView):
    def get(self, request):
        return Response(transfers.suggestions(request.user.id))


class AcceptSuggestions(APIView):
    def post(self, request):
        return Response(transfers.accept_suggestions(request.user.id))


class PairTransfers(APIView):
    def post(self, request):
        d = parse(PairInput, request.data)
        transfers.pair_transactions(request.user.id, d["txnIdA"], d["txnIdB"])
        return Response({"ok": True})

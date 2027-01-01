from collections import Counter

from django.db import IntegrityError, transaction
from django.db.models import Count, OuterRef, Subquery
from django.db.models.functions import Coalesce
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..db import contains_ci_expr, query
from ..fields import Choice, Id, Many, Num, Pattern, Str, parse
from ..http import ApiError
from ..models import Category, CategoryRule, Transaction
from ..services.categories import ensure_system_categories, slugify, unique_slug
from ..services.categorize import Categorizer
from .base import body, path_id

MATCH_TYPES = ["payee_contains", "note_contains", "raw_contains"]
KEYWORD_PRIORITY = 5


class CategoryInput(serializers.Serializer):
    name = Str(trim_whitespace=True, min_length=1, max_length=60)
    slug = Pattern(r"[a-z0-9-]+", min_length=1, max_length=80, required=False)
    kind = Choice(["expense", "income"])
    icon = Str(max_length=16, required=False)
    keywords = Many(
        child=Str(trim_whitespace=True, min_length=2, max_length=60), max_length=20, required=False
    )


class CategoryPatch(serializers.Serializer):
    name = Str(trim_whitespace=True, min_length=1, max_length=60, required=False)
    icon = Str(max_length=16, required=False, allow_null=True)


class RuleInput(serializers.Serializer):
    matchType = Choice(MATCH_TYPES)
    matchValue = Str(min_length=1, max_length=200)
    categoryId = Id()
    priority = Num(ge=0, le=1000, integer=True, default=0)


def _wire(c: Category) -> dict:
    return {
        "id": c.id,
        "slug": c.slug,
        "name": c.name,
        "kind": c.kind,
        "icon": c.icon,
        "isSystem": c.is_system,
    }


def _with_counts(user_id):
    per_category = (
        Transaction.objects.filter(category_id=OuterRef("id"), user_id=OuterRef("user_id"))
        .values("category_id")
        .annotate(n=Count("id"))
        .values("n")
    )
    return Category.objects.filter(user_id=user_id).annotate(
        txn_count=Coalesce(Subquery(per_category), 0)
    )


def _own(request, category_id) -> Category:
    category = Category.objects.filter(id=path_id(category_id), user_id=request.user.id).first()
    if not category:
        raise ApiError(404, "Not found")
    return category


def _assert_name_free(user_id, kind, name, except_id=None):
    params = [user_id, kind, name]
    exclude = ""
    if except_id is not None:
        params.append(except_id)
        exclude = f" AND id <> ${len(params)}"
    taken = query(
        f"""SELECT 1 FROM categories WHERE user_id = $1 AND kind = $2 AND lower(name) = lower($3){exclude}""",
        params,
    ).first
    if taken:
        raise ApiError(409, f"You already have a {kind} category named “{name}”.")


class Categories(APIView):
    def get(self, request):
        ensure_system_categories(request.user.id)
        rows = _with_counts(request.user.id).order_by("kind", "name")
        return Response([{**_wire(c), "txnCount": c.txn_count} for c in rows])

    def post(self, request):
        d = parse(CategoryInput, request.data)
        user_id = request.user.id
        ensure_system_categories(user_id)
        _assert_name_free(user_id, d["kind"], d["name"])
        keywords = list({k.lower(): k for k in reversed(d.get("keywords", []))}.values())[::-1]
        with transaction.atomic():
            category = self._create(user_id, d)
            retagged = self._use_keywords(user_id, category, keywords) if keywords else 0
        extra = {"rulesCreated": len(keywords), "retaggedCount": retagged}
        return Response({**_wire(category), **extra}, status=201)

    @staticmethod
    def _create(user_id, d) -> Category:
        for _ in range(5):
            taken = set(Category.objects.filter(user_id=user_id).values_list("slug", flat=True))
            slug = d.get("slug") or unique_slug(slugify(d["name"]), taken)
            try:
                with transaction.atomic():
                    return Category.objects.create(
                        user_id=user_id, slug=slug, name=d["name"], kind=d["kind"], icon=d.get("icon")
                    )
            except IntegrityError:  # another request took the slug or the name
                if "slug" in d:
                    raise ApiError(409, "Slug already exists")
                _assert_name_free(user_id, d["kind"], d["name"])
        raise ApiError(409, "Could not allocate a unique slug, please retry")

    @staticmethod
    def _use_keywords(user_id, category, keywords) -> int:
        """Turn keywords into rules and tag the uncategorised rows they match."""
        CategoryRule.objects.bulk_create(
            CategoryRule(
                user_id=user_id,
                match_type="payee_contains",
                match_value=k,
                category=category,
                priority=KEYWORD_PRIORITY,
            )
            for k in keywords
        )
        direction = "credit" if category.kind == "income" else "debit"
        params = [user_id, category.id, direction]
        checks = []
        for k in keywords:
            params.append(k)
            checks.append(contains_ci_expr("t.payee", f"${len(params)}"))
        return query(
            f"""UPDATE transactions AS t SET category_id = $2, needs_review = false
                WHERE t.user_id = $1 AND t.category_id IS NULL AND t.direction = $3
                  AND t.payee IS NOT NULL
                  AND ({' OR '.join(checks)})""",
            params,
        ).rowcount


class CategoryDetail(APIView):
    def patch(self, request, id):
        path_id(id)
        d = parse(CategoryPatch, request.data)
        category = _own(request, id)
        if "name" in d:
            _assert_name_free(request.user.id, category.kind, d["name"], category.id)
        for field, value in d.items():
            setattr(category, field, value)
        try:
            with transaction.atomic():
                category.save(update_fields=list(d))
        except IntegrityError:
            raise ApiError(409, f"You already have a {category.kind} category named “{category.name}”.")
        updated = _with_counts(request.user.id).get(id=category.id)
        return Response({**_wire(updated), "txnCount": updated.txn_count})

    @transaction.atomic
    def delete(self, request, id):
        """Rows move to ?reassignTo=<category of the same kind>, else back to the review queue."""
        category = _own(request, id)
        if category.is_system:
            raise ApiError(409, "Built-in categories cannot be deleted")
        rows = Transaction.objects.filter(user_id=request.user.id, category=category)
        target = request.query_params.get("reassignTo")
        reassigned = unassigned = 0
        if target and target != "none":
            message = "reassignTo must be another category of the same kind (expense/income)"
            target = path_id(target, message, 400)
            if (
                target == str(category.id)
                or not Category.objects.filter(
                    id=target, user_id=request.user.id, kind=category.kind
                ).exists()
            ):
                raise ApiError(400, message)
            reassigned = rows.update(category_id=target, needs_review=False)
        else:
            unassigned = rows.update(category_id=None, needs_review=True)
        CategoryRule.objects.filter(user_id=request.user.id, category=category).delete()
        category.delete()
        return Response({"deleted": True, "reassigned": reassigned, "unassigned": unassigned})


def _rule_wire(r: CategoryRule) -> dict:
    return {
        "id": r.id,
        "matchType": r.match_type,
        "matchValue": r.match_value,
        "priority": r.priority,
        "categoryId": r.category_id,
    }


class Rules(APIView):
    def get(self, request):
        rules = (
            CategoryRule.objects.filter(user_id=request.user.id)
            .select_related("category")
            .order_by("-priority", "created_at")
        )
        return Response(
            [
                {
                    **_rule_wire(r),
                    "categoryName": r.category.name,
                    "categoryIcon": r.category.icon,
                }
                for r in rules
            ]
        )

    def post(self, request):
        d = parse(RuleInput, request.data)
        if not Category.objects.filter(id=d["categoryId"], user_id=request.user.id).exists():
            raise ApiError(400, "Invalid category")
        rule = CategoryRule.objects.create(
            user_id=request.user.id,
            match_type=d["matchType"],
            match_value=d["matchValue"].strip(),
            category_id=d["categoryId"],
            priority=d["priority"],
        )
        return Response(_rule_wire(rule), status=201)


class RuleDetail(APIView):
    def delete(self, request, id):
        found = CategoryRule.objects.filter(id=path_id(id), user_id=request.user.id)
        if not found.delete()[0]:
            raise ApiError(404, "Not found")
        return Response({"ok": True})


class ApplyRules(APIView):
    """Categorise again: rows needing review, or every row with onlyUncategorized=false."""

    @transaction.atomic
    def post(self, request):
        only_open = body(request).get("onlyUncategorized") is not False
        rows = query(
            f"""SELECT id, category_id, direction, payee, note, raw_text, needs_review
                FROM transactions WHERE user_id = $1
                {"AND (category_id IS NULL OR needs_review = true)" if only_open else ""}""",
            [request.user.id],
        ).rows
        categorizer = Categorizer(request.user.id, bulk=True)
        updated = 0
        sources = Counter()
        for t in rows:
            found = categorizer.resolve(
                payee=t["payee"], note=t["note"], raw_text=t["raw_text"], direction=t["direction"]
            )
            if not found.category_id:
                continue
            changed = found.category_id != t["category_id"]
            if changed or t["needs_review"]:
                Transaction.objects.filter(id=t["id"]).update(
                    category_id=found.category_id, needs_review=False
                )
            if changed:
                updated += 1
                sources[found.source] += 1
        return Response(
            {
                "scanned": len(rows),
                "updated": updated,
                "unchanged": len(rows) - updated,
                "bySource": {s: sources[s] for s in ("rule", "history", "heuristic")},
            }
        )

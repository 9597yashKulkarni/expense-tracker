from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..db import next_month_expr, query
from ..fields import Id, Month, Num, parse
from ..http import ApiError
from ..jscompat import num
from ..models import Budget, Category
from ..services.household_core import budget_status


class BudgetInput(serializers.Serializer):
    categoryId = Id()
    month = Month()
    limitAmount = Num(gt=0)


def month_param(request) -> str:
    try:
        return Month().run_validation(request.query_params.get("month"))
    except serializers.ValidationError:
        raise ApiError(400, "Query month=YYYY-MM required")


class Budgets(APIView):
    def get(self, request):
        month = month_param(request)
        rows = query(
            f"""SELECT b.id, b.category_id, b.limit_amount, c.name AS category_name, c.icon AS category_icon,
                      COALESCE(SUM(t.amount), 0) AS spent
               FROM budgets b
               JOIN categories c ON c.id = b.category_id
               LEFT JOIN transactions t ON t.category_id = b.category_id
                 AND t.user_id = b.user_id AND t.direction = 'debit' AND NOT t.is_transfer
                 AND t.booked_at >= b.month_year
                 AND t.booked_at < {next_month_expr("b.month_year")}
               WHERE b.user_id = $1 AND b.month_year = $2
               GROUP BY b.id, c.name, c.icon
               ORDER BY c.name""",
            [request.user.id, f"{month}-01"],
        ).rows
        return Response(
            [
                {
                    "id": r["id"],
                    "categoryId": r["category_id"],
                    "categoryName": r["category_name"],
                    "categoryIcon": r["category_icon"],
                    "month": month,
                    **budget_status(num(r["limit_amount"]), num(r["spent"])),
                }
                for r in rows
            ]
        )

    def put(self, request):
        d = parse(BudgetInput, request.data)
        if not Category.objects.filter(id=d["categoryId"], user_id=request.user.id).exists():
            raise ApiError(400, "Invalid category")
        Budget.objects.bulk_create(
            [
                Budget(
                    user_id=request.user.id,
                    category_id=d["categoryId"],
                    month_year=f"{d['month']}-01",
                    limit_amount=d["limitAmount"],
                )
            ],
            update_conflicts=True,
            unique_fields=["user_id", "category_id", "month_year"],
            update_fields=["limit_amount"],
        )
        return Response({"ok": True})

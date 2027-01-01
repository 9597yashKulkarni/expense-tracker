from django.db import DatabaseError
from django.urls import re_path
from rest_framework.response import Response

from .db import query
from .views import accounts, auth, budgets, categories, dashboard, household, imports, investments
from .views import transactions as txns


class Health(auth.Public):
    def get(self, request):
        try:
            query("SELECT 1")
        except DatabaseError:
            return Response({"ok": False, "error": "Database unavailable"}, status=503)
        return Response({"ok": True})


def route(pattern: str, view, **options):
    """`:id` matches one path segment; a trailing slash is optional."""
    regex = pattern.replace(":id", "(?P<id>[^/]+)")
    return re_path(rf"^{regex}/?$", view.as_view(**options))


# Literal paths come before `:id` ones.
urlpatterns = [
    route("health", Health),
    route("auth/register", auth.Register),
    route("auth/login", auth.Login),
    route("auth/google", auth.GoogleLogin),
    route("auth/config", auth.AuthConfig),
    route("me", auth.Me),
    route("accounts", accounts.Accounts),
    route("accounts/joint-candidates", accounts.JointCandidates),
    route("accounts/:id", accounts.AccountDetail),
    route("accounts/:id/link-joint", accounts.LinkJoint),
    route("accounts/:id/balances", accounts.AccountBalances),
    route("categories", categories.Categories),
    route("categories/:id", categories.CategoryDetail),
    route("category-rules", categories.Rules),
    route("category-rules/apply-all", categories.ApplyRules),
    route("category-rules/:id", categories.RuleDetail),
    route("transactions", txns.Transactions),
    route("transactions/review-count", txns.ReviewCount),
    route("transactions/review-groups", txns.ReviewGroups),
    route("transactions/review-groups/apply", txns.ReviewApply),
    route("transactions/review-groups/mark-transfers", txns.ReviewTransfers, mark_all=True),
    route("transactions/review-groups/find-matches", txns.ReviewTransfers),
    route("transactions/:id", txns.TransactionDetail),
    route("transactions/:id/category", txns.TransactionCategory),
    route("transactions/:id/personal", txns.TransactionPersonal),
    route("transactions/:id/transfer", txns.TransactionTransfer),
    route("transactions/:id/link-candidates", txns.LinkCandidates),
    route("transfers/detect", txns.DetectTransfers),
    route("transfers/suggestions", txns.TransferSuggestions),
    route("transfers/accept-suggestions", txns.AcceptSuggestions),
    route("transfers/pair", txns.PairTransfers),
    route("budgets", budgets.Budgets),
    route("dashboard/summary", dashboard.Summary),
    route("household", household.HouseholdRoot),
    route("household/join", household.Join),
    route("household/leave", household.Leave),
    route("household/owner", household.Owner),
    route("household/members/:id", household.Member),
    route("household/invites", household.Invites),
    route("household/invites/:id", household.Invite),
    route("household/summary", household.Summary),
    route("household/transactions", household.Transactions),
    route("household/net-worth", household.NetWorth),
    route("household/budgets", household.Budgets),
    route("holdings", investments.Holdings),
    route("holdings/snapshots", investments.HoldingSnapshots),
    route("holdings/:id", investments.HoldingDetail),
    route("investments/import/cas", investments.ImportCas),
    route("investments/import/broker", investments.ImportBroker),
    route("investments/refresh-prices", investments.RefreshPrices),
    route("investments/summary", investments.InvestmentSummary),
    route("imports/statement", imports.ImportRows),
    route("imports/statement/excel", imports.ImportExcel),
    route("imports/statement/pdf", imports.ImportPdf),
    route("imports/reparse", imports.Reparse),
]

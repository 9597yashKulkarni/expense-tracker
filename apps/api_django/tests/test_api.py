"""Endpoints against a real PostgreSQL test database."""

import io

import openpyxl
import pytest
from django.core.management import call_command

from expenses.models import Transaction
from expenses.services import import_batch

from .statements import SCB

ID = "00000000-0000-4000-8000-000000000000"


# ---- accounts, sign-in and input checks ----


def test_sign_in(signup, user):
    again = {"email": user.get("/me")["email"], "password": "password-123"}
    assert user.post("/auth/login", again)["user"]["id"] == user.id
    assert user.post("/auth/login", {**again, "password": "nope"}, 401) == {"error": "Invalid email or password"}
    assert user.post("/auth/register", {**again, "displayName": "x"}, 409) == {"error": "Email already registered"}
    user.http.credentials(HTTP_AUTHORIZATION="Bearer nonsense")
    user.get("/transactions", 401)


def test_google_sign_in(db, settings, monkeypatch):
    from rest_framework.test import APIClient
    from expenses.views import auth as auth_views

    client = APIClient()
    settings.GOOGLE_CLIENT_ID = ""
    assert client.get("/auth/config").json() == {"googleClientId": None}
    assert client.post("/auth/google", {"idToken": "1234567890"}, format="json").status_code == 503

    settings.GOOGLE_CLIENT_ID = "test-client-id.apps.googleusercontent.com"
    assert client.get("/auth/config").json() == {"googleClientId": "test-client-id.apps.googleusercontent.com"}

    monkeypatch.setattr(
        auth_views,
        "_verify_google_token",
        lambda tok: {"email": "GmailUser@gmail.com", "email_verified": True, "name": "Gmail User"}
        if tok == "valid-google-token"
        else (_ for _ in ()).throw(ValueError("bad")),
    )
    assert client.post("/auth/google", {"idToken": "bad-google-token"}, format="json").status_code == 401

    created = client.post("/auth/google", {"idToken": "valid-google-token"}, format="json")
    assert created.status_code == 201
    body = created.json()
    assert body["user"]["email"] == "gmailuser@gmail.com"
    assert body["user"]["displayName"] == "Gmail User"
    assert body["token"]

    # Signing in again returns the same user with 200.
    again = client.post("/auth/google", {"idToken": "valid-google-token"}, format="json")
    assert again.status_code == 200
    assert again.json()["user"]["id"] == body["user"]["id"]

    # Password login on a Google-only account returns 401 cleanly (no bcrypt crash).
    pw = client.post("/auth/login", {"email": "gmailuser@gmail.com", "password": "any-password"}, format="json")
    assert pw.status_code == 401


def test_errors_are_json(user):
    assert user.get("/nope", 404) == {"error": "Not found"}
    error = user.post("/accounts", {"name": "", "kind": "x", "shareWithHousehold": "yes"}, 400)["error"]
    assert error["fieldErrors"]["name"] == ["String must contain at least 1 character(s)"]
    assert error["fieldErrors"]["shareWithHousehold"] == ["Expected boolean, received string"]
    assert error["fieldErrors"]["kind"][0].startswith("Invalid enum value. Expected 'savings' | ")


@pytest.mark.parametrize("change", [{"amount": 0}, {"amount": "5"}, {"amount": True}, {"bookedAt": "1/6/26"}, {"accountId": ID}, {"payee": None}])
def test_bad_transactions_are_refused(user, change):
    good = {"accountId": user.account(), "bookedAt": "2026-06-01", "amount": 5, "direction": "debit"}
    user.post("/transactions", {**good, **change}, 400)


def test_users_cannot_reach_each_others_data(signup, user):
    other = signup("Other")
    mine, theirs = user.account(), other.account()
    row = user.txn(mine, 10)["id"]
    other.patch(f"/transactions/{row}", {"note": "x"}, 404)
    other.delete(f"/transactions/{row}", 404)
    other.patch(f"/accounts/{mine}", {"name": "x"}, 404)
    other.get(f"/accounts/{mine}/balances", 404)
    user.patch(f"/transactions/{row}", {"accountId": theirs}, 400)
    user.patch(f"/transactions/{row}", {"categoryId": other.categories()["groceries"]}, 400)
    assert other.get("/transactions") == []


# ---- transactions and categories ----


def test_transaction_list(user):
    account = user.account()
    for i in range(5):
        user.txn(account, 10 + i, day=f"2026-0{5 + i % 2}-01")
    assert len(user.get("/transactions?limit=2&offset=4")) == 1 and user.last["X-Total-Count"] == "5"
    assert {t["bookedAt"] for t in user.get("/transactions?month=2026-05")} == {"2026-05-01"}
    first = user.get("/transactions")[0]
    assert (first["amount"], first["bookedAt"]) == (13, "2026-06-01") and first["createdAt"].endswith("Z")
    user.post("/transactions", {"accountId": account, "bookedAt": "2026-06-01", "amount": 13, "direction": "debit", "payee": "Shop"}, 409)


def test_rules_come_before_history_and_keywords(user):
    account, cats = user.account(), user.categories()
    assert user.txn(account, 1, payee="Swiggy")["categoryId"] == cats["food-dining"]
    unknown = user.txn(account, 2, payee="Ramesh Stores")
    twin = user.txn(account, 3, payee="Ramesh Stores")
    assert unknown["needsReview"] is True
    done = user.patch(f"/transactions/{unknown['id']}/category", {"categoryId": cats["groceries"]})
    assert done["similarUpdated"] == 1
    assert user.txn(account, 4, payee="Ramesh Stores")["categoryId"] == cats["groceries"]  # history
    user.post("/category-rules", {"matchType": "payee_contains", "matchValue": "ramesh", "categoryId": cats["shopping"]}, 201)
    assert user.txn(account, 5, payee="Ramesh Stores")["categoryId"] == cats["shopping"]
    user.patch(f"/transactions/{twin['id']}/category", {"categoryId": cats["salary"]}, 400)


def test_custom_category_lifecycle(user):
    account = user.account()
    user.txn(account, 1, payee="FishShop Koramangala")
    fish = user.post("/categories", {"name": "Fish", "kind": "expense", "keywords": ["fishshop", "FishShop"]}, 201)
    assert (fish["slug"], fish["rulesCreated"], fish["retaggedCount"]) == ("fish", 1, 1)
    user.post("/categories", {"name": "fish", "kind": "expense"}, 409)
    user.delete(f"/categories/{user.categories()['groceries']}", 409)
    assert user.delete(f"/categories/{fish['id']}")["unassigned"] == 1
    assert user.get("/transactions/review-count") == {"count": 1}


def test_backfill_fills_missing_merchant_keys(user):
    account = user.account()
    row = user.txn(account, 10, payee="UPI/412345678901/RAMESH KUMAR/r@ybl/x")
    blank = user.txn(account, 11, payee="12345")
    Transaction.objects.update(merchant_key=None)
    call_command("backfill_merchant_keys")
    keys = dict(Transaction.objects.values_list("id", "merchant_key"))
    assert {str(k): v for k, v in keys.items()} == {row["id"]: "ramesh kumar", blank["id"]: ""}


def test_review_groups(user):
    account, cats = user.account(), user.categories()
    for amount in (10, 20):
        user.txn(account, amount, payee="UPI/412345678901/RAMESH KUMAR/r@ybl/x")
    (group,) = user.get("/transactions/review-groups")
    assert (group["merchantKey"], group["count"], group["totalDebit"]) == ("ramesh kumar", 2, 30)
    body = {"merchantKey": group["merchantKey"], "direction": "debit", "categoryId": cats["groceries"]}
    assert user.post("/transactions/review-groups/apply", body) == {"updated": 2}
    assert user.get("/category-rules")[0]["matchValue"] == "Ramesh Kumar"


def test_budgets_and_dashboard_leave_transfers_out(user):
    a, b, cats = user.account("A"), user.account("B"), user.categories()
    user.txn(a, 900, payee="Swiggy")
    user.txn(a, 5000, payee="to B")
    user.txn(b, 5000, "credit", payee="from A")
    assert user.post("/transfers/detect")["paired"] == 1
    user.put("/budgets", {"categoryId": cats["food-dining"], "month": "2026-06", "limitAmount": 1000})
    (budget,) = user.get("/budgets?month=2026-06")
    assert (budget["spent"], budget["alert"]) == (900, "warning")
    s = user.get("/dashboard/summary?month=2026-06")
    assert (s["expenses"], s["income"], s["transactionCount"], s["budgetAlertsCount"]) == (900, 0, 1, 1)


# ---- statement import ----


def csv(*lines):
    head = "Date,Narration,Withdrawal Amt.,Deposit Amt.,Closing Balance"
    file = io.BytesIO("\n".join([head, *lines]).encode())
    file.name = "statement.csv"
    return file


def test_import_keeps_file_order_and_skips_repeats(user):
    account = user.account()
    lines = [f"01/04/26,Shop {i},{i + 1}.00,,{900 - i}.00" for i in range(12)]
    first = user.upload("/imports/statement/excel", csv(*lines), accountId=account)
    assert (first["inserted"], first["parsed"], first["fileName"]) == (12, 12, "statement.csv")
    newest_first = [t["payee"] for t in user.get("/transactions")]
    assert newest_first == [f"Shop {i}" for i in reversed(range(12))]
    again = user.upload("/imports/statement/excel", csv(*lines), accountId=account, incremental="false")
    assert (again["inserted"], again["duplicates"]) == (0, 12)


def test_look_alikes_in_one_file_are_kept(user):
    row = {"bookedAt": "2026-04-01", "amount": 20, "direction": "debit", "payee": "Metro"}
    body = {"accountId": user.account(), "rows": [row, row], "incremental": False}
    assert user.post("/imports/statement", body)["inserted"] == 2
    assert user.post("/imports/statement", body)["duplicates"] == 2


def test_workbook_mixing_whole_and_decimal_balances(user):
    book, file = openpyxl.Workbook(), io.BytesIO()
    for row in (["Date", "Description", "Debit", "Credit", "Balance"], ["01/06/2026", "A", 10, None, 990], ["02/06/2026", "B", None, 0.5, 990.5], ["03/06/2026", "C", 0.5, None, 990]):  # fmt: skip
        book.active.append(row)
    book.save(file)
    file.seek(0)
    file.name = "s.xlsx"
    account = user.account()
    assert user.upload("/imports/statement/excel", file, accountId=account)["inserted"] == 3
    assert user.get(f"/accounts/{account}/balances")[0]["balance"] == 990


def test_preview_saves_nothing(user):
    r = user.upload("/imports/statement/excel", csv("01/04/26,Shop,5.00,,95.00"), accountId=user.account(), dryRun="true")
    assert (r["dryRun"], r["parsed"]) == (True, 1) and user.get("/transactions") == []


def test_replace_corrects_rows_and_keeps_categories(user):
    account, cats = user.account(), user.categories()
    user.upload("/imports/statement/excel", csv("01/04/26,Zed,500.00,,500.00"), accountId=account)
    row = user.get("/transactions")[0]["id"]
    user.patch(f"/transactions/{row}/category", {"categoryId": cats["gifts"] if "gifts" in cats else cats["shopping"]})
    kept = user.get("/transactions")[0]["categoryId"]
    result = user.upload("/imports/statement/excel", csv("01/04/26,Zed,50.00,,950.00"), accountId=account, replace="true")
    assert (result["replaced"], result["inserted"]) == (1, 1)
    (now,) = user.get("/transactions")
    assert (now["amount"], now["categoryId"]) == (50, kept)


def test_failed_replace_leaves_the_old_rows(user, monkeypatch):
    account = user.account()
    user.upload("/imports/statement/excel", csv("01/04/26,Zed,500.00,,500.00"), accountId=account)

    def fail(*args, **kwargs):
        raise RuntimeError("disk full")

    monkeypatch.setattr(import_batch, "insert_transaction", fail)
    user.upload("/imports/statement/excel", csv("01/04/26,Zed,50.00,,950.00"), 500, accountId=account, replace="true")
    assert [t["amount"] for t in user.get("/transactions")] == [500]


def test_unreadable_files(user):
    for kind, label in (("excel", "Excel"), ("pdf", "PDF")):
        file = io.BytesIO(b"PK\x03\x04garbage")
        file.name = "x"
        error = user.upload(f"/imports/statement/{kind}", file, 422, accountId=user.account())["error"]
        assert error.startswith(f"Could not parse {label}: ")


def test_reparse_previews_then_corrects(user):
    from expenses.parsers.statement import parse_statement_text

    account = user.account()
    rows = [{k: r[k] for k in ("bookedAt", "amount", "direction", "payee", "rawText") if r.get(k)} for r in parse_statement_text(SCB)["rows"]]
    rows[1]["amount"] = 120550  # as an older parser read it
    user.post("/imports/statement", {"accountId": account, "rows": rows})
    assert user.post("/imports/reparse")["dryRun"] is True
    assert Transaction.objects.filter(amount=120550).count() == 1
    user.post("/imports/reparse", {"dryRun": False})
    assert sorted(t["amount"] for t in user.get("/transactions")) == [100, 20550, 112275]


# ---- household ----


def share(user, account, on=True):
    user.patch(f"/accounts/{account}", {"shareWithHousehold": on})


def seen(user):
    return [t["payee"] for t in user.get("/household/transactions")]


def test_nothing_is_visible_without_consent(family):
    owner, member = family
    shared, private = member.account("Shared"), member.account("Private")
    member.txn(shared, 10, payee="Visible", rawText="SECRET REF")
    member.txn(private, 20, payee="Hidden")
    assert seen(owner) == [] and owner.get("/household/net-worth")["accounts"] == []
    share(member, shared)
    assert seen(owner) == ["Visible"] and b"SECRET" not in owner.last.content
    assert owner.get("/household/summary?period=all")["spent"] == 10
    share(member, shared, on=False)
    assert seen(owner) == []


def test_leaving_stops_sharing(family):
    owner, member = family
    account = member.account()
    share(member, account)
    member.txn(account, 10)
    member.post("/household/leave")
    assert seen(owner) == [] and member.get("/accounts")[0]["shareWithHousehold"] is False
    member.get("/household/summary", 404)
    owner.delete("/household")


def test_outsiders_and_members_cannot_act_as_owner(family, signup):
    owner, member = family
    outsider = signup("Out")
    member.post("/household/invites", {}, 403)
    member.put("/household/budgets", {"categorySlug": "groceries", "month": "2026-06", "limitAmount": 5}, 403)
    code = owner.post("/household/invites", {}, 201)["code"]
    outsider.post("/household/join", {"code": code})
    signup("Late").post("/household/join", {"code": code}, 410)


def test_six_members_at_most(family, signup):
    owner, _ = family
    codes = [owner.post("/household/invites", {}, 201)["code"] for _ in range(4)]
    owner.post("/household/invites", {}, 409)
    for i, code in enumerate(codes):
        signup(f"M{i}").post("/household/join", {"code": code})
    assert owner.get("/household")["household"]["memberCount"] == 6
    owner.post("/household/invites", {}, 409)


def test_joint_account_counts_once_and_personal_rows_stay_hidden(family):
    owner, member = family
    a, b = owner.account("Joint A"), member.account("Joint B")
    share(owner, a)
    share(member, b)
    owner.post(f"/accounts/{a}/link-joint", {"withAccountId": b})
    for u, account in ((owner, a), (member, b)):
        u.txn(account, 500, payee="Swiggy")
    member.txn(b, 70, payee="Gift shop")
    assert sorted(seen(owner)) == ["Gift shop", "Swiggy"]
    gift = next(t for t in member.get("/transactions") if t["payee"] == "Gift shop")
    member.patch(f"/transactions/{gift['id']}/personal", {"isPersonal": True})
    assert seen(owner) == ["Swiggy"]


def test_transfer_between_members_needs_both_accounts_shared(family):
    owner, member = family
    a, b = owner.account("A"), member.account("B main")
    got = owner.txn(a, 327000, "credit", "2026-06-03", "GAURI VIVEK BALLAL")["id"]
    sent = member.txn(b, 327000, "debit", "2026-06-01", "YASH TEST")["id"]
    assert owner.get(f"/transactions/{got}/link-candidates") == []
    singles = owner.get("/transfers/suggestions")["singles"]
    assert singles[0]["reason"] == "Looks like money from Gauri Vivek Ballal"
    share(owner, a)
    share(member, b)
    assert owner.get(f"/transactions/{got}/link-candidates")[0]["id"] == sent
    owner.post("/transfers/pair", {"txnIdA": got, "txnIdB": sent})
    partner = owner.get("/transactions")[0]["transferPartner"]
    assert (partner["accountName"], partner["ownerName"]) == ("B main", "Gauri Vivek Ballal")
    owner.patch(f"/transactions/{got}/transfer", {"isTransfer": False})
    assert member.get("/transactions")[0]["transferPairId"] is None

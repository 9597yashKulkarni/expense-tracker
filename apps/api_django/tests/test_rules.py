"""Business rules that need no database."""

from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import pytest

from expenses.http import ApiError
from expenses.management.commands.categorisation_eval import evaluate
from expenses.services import household_core as hc
from expenses.services.balances import closing_balance
from expenses.services.categories import match_heuristic_slug, slugify, unique_slug
from expenses.services.categorize import Sample, pick_from_history
from expenses.services.merchant import merchant_key, merchant_label
from expenses.services.period import period_clause, resolve_period
from expenses.services.transfers import (
    NameHint,
    Row,
    detect_pairs,
    is_pairable,
    looks_like_self_transfer,
    match_name_hint,
    suggest,
    unambiguous,
)

# ---- merchants and categories ----


@pytest.mark.parametrize(
    "text, key",
    [
        ("UPI/412345678901/SWIGGY/swiggy@icici/Payment", "swiggy"),
        ("UPI/DR/412345678901/ZOMATO/zomato@hdfcbank/Payment", "zomato"),
        ("UPI-SWIGGY-swiggy@icici-ICIC0000007-412345678901-UPI", "swiggy"),
        ("UPI/412345678901/MR RAHUL KUMAR/rahul@okaxis/Sent", "rahul kumar"),
        ("UPI/CR/412345678901/Priya Sharma/priya@ybl/Rent", "priya sharma"),
        ("POS 437546XXXXXX1234 SWIGGY BANGALORE IN", "swiggy"),
        ("POS 437546XXXXXX1234 AMAZON PAY INDIA MUMBAI", "amazon"),
        ("NEFT-HDFCN52026012345678-AMDOCS DEVELOPMENT CENTRE INDIA PVT LTD-SALARY", "amdocs development centre"),
        ("IMPS-412345678901-RAHUL KUMAR-HDFC-XXXXXXXX1234-rent", "rahul kumar"),
        ("NACH-DR-HDFC LIFE INSURANCE CO-123456", "hdfc life insurance"),
        ("ACH D- TP ACH GROWW-1234567", "groww"),
        ("ATM WDL 437546XXXXXX1234 BANGALORE", "atm cash withdrawal"),
        ("NFS CASH WITHDRAWAL 12345678", "atm cash withdrawal"),
        ("INT.PD:01-04-2026 TO 30-06-2026", "interest credit"),
        ("Interest credited for the quarter", "interest credit"),
        ("ECS/ICICI PRU LIFE/123456789", "icici pru life"),
        ("UBER INDIA SYSTEMS PVT LTD", "uber"),
        ("UPI/412345678901/OLA/olacabs@axl/Payment", "ola"),
        ("BIGBASKET 1234", "bigbasket"),
        ("UPI/412345678901/Blinkit/blinkitt@paytm/UPI", "blinkit"),
        ("UPI/412345678901/Zepto/zepto@ybl/", "zepto"),
        ("IRCTC 123456789", "irctc"),
        ("UPI/412345678901/DMART AVENUE SUPERMARTS/dmart@hdfcbank/pay", "dmart avenue supermarts"),
        ("Bharti Airtel Limited", "bharti airtel"),
        ("UPI-JIO PREPAID-jio@sbi-SBIN0000001-5555-Recharge", "jio prepaid"),
        ("UPI/412345678901/Flipkart Payments/flipkart@axisbank/Pay", "flipkart payments"),
        ("UPI/412345678901/ZEROTHA BROKING LTD/zerodha@hdfcbank/", "zerotha broking"),
        ("Zerodha Broking Ltd", "zerodha broking"),
        ("UPI/412345678901/LIC OF INDIA/lic@icici/premium", "lic of india"),
        ("NACH-DR-BAJAJ FINANCE LTD-98765432", "bajaj finance"),
        ("POS 437546XXXXXX1234 DOMINOS PIZZA PUNE IN", "dominos pizza"),
        ("UPI/CR/412345678901/AMAZON PAY/refund@apl/Refund", "amazon"),
        ("NEFT CR-SBIN0001234-ACME TECHNOLOGIES PVT LTD-SALARY-N123456789", "acme"),
        ("SWIGGY LIMITED", "swiggy"),
        ("  swiggy   ", "swiggy"),
        ("UPI/412345678901/Uber/uber.payu@hdfcbank/Payment", "uber"),
        ("UPI/412345678901/MAKEMYTRIP INDIA PVT LTD/mmt@icici/pay", "makemytrip"),
        ("UPI/412345678901/Netflix Entertainment Services/netflix@ybl/mandate", "netflix entertainment"),
        ("POS 437546XXXXXX1234 STARBUCKS 12345 MUMBAI IN", "starbucks"),
        ("UPI/DR/412345678901/PHONEPE RECHARGE/phonepe@ybl/Pay", "phonepe recharge"),
        ("RTGS-HDFCR52026010100001-BUILDER CONSTRUCTIONS LTD", "builder constructions"),
        ("UPI/DR/412345678901/Mrs Anita Verma/anita@oksbi/Gift", "anita verma"),
        ("UPI/DR/412345678901/SRI SAI MEDICALS/paytm.s1@paytm/Pay", "sai medicals"),
        ("BillDesk BBPS BESCOM ELECTRICITY 5551234567", "billdesk bbps bescom"),
        ("1234567890", ""),
        (None, ""),
    ],
)
def test_merchant_key(text, key):
    assert merchant_key(text, None) == key


def test_merchant_key_prefers_the_payee():
    assert merchant_key("Swiggy", "UPI/1/ZOMATO/z@icici") == "swiggy"
    assert merchant_key("", "UPI/412345678901/ZOMATO/zomato@icici/Payment") == "zomato"
    assert merchant_key("x", "UPI/412345678901/BIGBASKET/bb@ybl/p") == "bigbasket"


def test_merchant_label():
    assert merchant_label("hdfc life insurance") == "HDFC Life Insurance"
    assert merchant_label("", "Some Payee") == "Some Payee"


@pytest.mark.parametrize(
    "payee, direction, slug",
    [
        ("UPI/123/Swiggy Instamart/x@ybl", "debit", "groceries"),
        ("UPI/123/Swiggy/x@ybl", "debit", "food-dining"),
        ("Amazon Prime Membership", "debit", "subscriptions"),
        ("Amazon Seller Services", "debit", "shopping"),
        ("LIC Housing Finance", "debit", "emi-loans"),
        ("LIC of India premium", "debit", "insurance"),
        ("UPI/412345678901/Some Person/x@ybl/Pay", "debit", None),
        ("Cola Shop", "debit", None),  # "ola" must not match inside a word
        ("ATM WDL 1234", "debit", "cash-withdrawal"),
        ("Refund from Amazon", "credit", "refunds-cashback"),
        ("INT.PD:01-04-2026 TO 30-06-2026", "credit", "interest"),
        ("Rent received tenant", "credit", "rental-income"),
        ("Amdocs salary", "credit", "salary"),
        ("Swiggy", "credit", None),  # expense keywords never file a credit
        ("Salary", "debit", None),
        ("", "debit", None),
    ],
)
def test_built_in_keywords(payee, direction, slug):
    assert match_heuristic_slug(payee, None, payee, direction) == slug


def test_keyword_scores_do_not_regress():
    r = evaluate()
    assert r["correct"] == r["labelled"] == 172 and r["false"] <= 2


def test_history_needs_a_clear_majority():
    a, b = Sample("a", 2, "2026-01-01"), Sample("b", 2, "2026-02-01")
    assert pick_from_history([]) is None
    assert pick_from_history([a]) == "a"
    assert pick_from_history([a, b]) is None
    assert pick_from_history([a, b], 0.5) == "b"  # tie: most recent
    assert pick_from_history([a, Sample("b", 1, "2026-02-01")]) == "a"


def test_slugs():
    assert [slugify(s) for s in ("Pet Care & Vet", "  Café   Runs! ", "!!!")] == ["pet-care-and-vet", "cafe-runs", "category"]
    assert unique_slug("pets", {"pets", "pets-2"}) == "pets-3"


# ---- periods and balances ----


def test_periods():
    def span(**q):
        p = resolve_period(q)
        return p.kind, p.start, p.end

    assert span(month="2026-12") == ("month", "2026-12-01", "2027-01-01")
    assert span(period="year", year="2025") == ("year", "2025-01-01", "2026-01-01")
    assert span(period="all") == ("all", None, None)
    assert resolve_period({}).kind == "month" and resolve_period({}, default_kind=None).kind is None
    assert resolve_period({"period": "year", "month": "2024-05"}).year == "2024"
    params = ["u"]
    sql = period_clause(resolve_period({"year": "2026"}), "t.booked_at", params)
    assert sql == " AND t.booked_at >= $2 AND t.booked_at < $3" and len(params) == 3


def test_closing_balance_is_the_last_row_of_the_latest_day():
    days = [("2026-10-01", 100), ("2026-10-03", 250.5), ("2026-10-03", 300), ("2026-10-02", 1)]
    assert closing_balance([{"bookedAt": d, "balance": b} for d, b in days]) == ("2026-10-03", 300)
    assert closing_balance([{"bookedAt": "2026-10-01"}]) is None


# ---- household ----

NOW = datetime(2026, 10, 24, 10, tzinfo=timezone.utc)


def invite(days, **changes):
    return {"revoked": False, "used_by": None, "used_at": None, "expires_at": NOW + timedelta(days=days), **changes}


def status_of(call, *args):
    with pytest.raises(ApiError) as e:
        call(*args)
    return e.value.status


def test_invite_codes():
    code = hc.generate_invite_code()
    assert hc.normalize_invite_code(hc.format_invite_code(code)) == code
    assert hc.normalize_invite_code(" abcd-efgh ") == "ABCDEFGH"
    assert [hc.normalize_invite_code(c) for c in ("ABCD-EFG", "ABCD-EFG0", None)] == [None] * 3


def test_only_active_invites_can_be_used():
    hc.assert_redeemable(invite(1), NOW)
    assert hc.invite_status(invite(-1, revoked=True), NOW) == "revoked"
    for bad in (invite(-1), invite(1, used_by="u"), invite(1, revoked=True)):
        assert status_of(hc.assert_redeemable, bad, NOW) == 410
    assert status_of(hc.assert_redeemable, None, NOW) == 404
    hc.assert_can_add_member(5)
    assert status_of(hc.assert_can_add_member, 6) == 409


def test_household_comes_from_membership_never_from_the_request():
    mine, share = SimpleNamespace(household_id="h1"), hc.resolve_share_update
    assert share({}, mine) is None
    assert share({"shareWithHousehold": True}, mine) == (True, "h1")
    assert share({"shareWithHousehold": False}, None) == (False, None)
    assert status_of(share, {"shareWithHousehold": True, "householdId": "other"}, mine) == 403
    assert status_of(share, {"shareWithHousehold": True}, None) == 409
    assert status_of(share, {"shareWithHousehold": False, "householdId": "h1"}, mine) == 400
    assert status_of(share, {"householdId": "h1"}, mine) == 400


def test_consent_sql_refuses_anything_but_a_placeholder():
    for bad in ("$1; DROP TABLE users", "abc"):
        with pytest.raises(ValueError):
            hc.shared_accounts_sql(bad)


def test_net_worth():
    def line(i, purpose, user, holdings, balance):
        return {
            "account_id": i, "account_name": i, "kind": "x", "purpose": purpose, "user_id": user, "display_name": user,
            "holdings_value": holdings, "snapshot_balance": balance, "snapshot_date": None,
        }  # fmt: skip

    nw = hc.build_net_worth(
        [line("1", "expense", "a", 0, 50000.5), line("2", "investment", "a", 120000, None),
         line("3", "liability", "b", 0, -30000), line("4", "liability", "b", 0, 5000)]
    )  # fmt: skip
    assert (nw["assets"], nw["liabilities"], nw["netWorth"]) == (170000.5, 35000, 135000.5)
    assert [m["netWorth"] for m in nw["members"]] == [170000.5, -35000]
    assert nw["accounts"][1]["balance"] is None


def test_joint_net_worth_keeps_the_latest_balance():
    rows = [
        {"account_id": "a", "joint_group_id": "g", "snapshot_date": "2026-03-01"},
        {"account_id": "b", "joint_group_id": "g", "snapshot_date": "2026-03-10"},
        {"account_id": "c", "joint_group_id": None, "snapshot_date": "2026-01-01"},
    ]
    assert [r["account_id"] for r in hc.dedupe_joint_net_worth(rows)] == ["b", "c"]


def test_budget_status():
    assert hc.budget_status(1000, 500) == {"limitAmount": 1000, "spent": 500, "remaining": 500, "percentUsed": 50, "alert": None}
    assert hc.budget_status(1000, 800)["alert"] == "warning"
    over = hc.budget_status(1000, 1500)
    assert (over["alert"], over["remaining"], over["percentUsed"]) == ("over", 0, 150)


# ---- transfers ----


def debit(i, account, day, amount=100, **k):
    return Row(i, account, f"2026-10-{day:02d}", amount, "debit", **k)


def credit(i, account, day, amount=100, **k):
    return Row(i, account, f"2026-10-{day:02d}", amount, "credit", **k)


def ids(edges):
    return [(e.debit.id, e.credit.id) for e in edges]


def test_pairs_need_another_account_the_same_amount_and_a_day_at_most():
    assert ids(detect_pairs([debit("d", "A", 1), credit("c", "B", 2)])) == [("d", "c")]
    for other in (credit("c", "A", 1), debit("c", "B", 1), credit("c", "B", 1, 100.5), credit("c", "B", 3)):
        assert detect_pairs([debit("d", "A", 1), other]) == []
    over_month_end = [Row("d", "A", "2026-09-30", 10, "debit"), Row("c", "B", "2026-10-01", 10, "credit")]
    assert len(detect_pairs(over_month_end)) == 1


def test_ambiguous_pairs_are_only_suggested():
    rows = [debit("d", "A", 1), credit("c1", "B", 1), credit("c2", "C", 1)]
    assert detect_pairs(rows) == []
    edges, _ = suggest(rows)
    assert len(edges) == 2 and unambiguous(edges) == []


def test_closest_date_wins_and_repeats_pair_one_to_one():
    assert ids(detect_pairs([debit("d", "A", 5), credit("c1", "B", 3), credit("c2", "B", 5)])) == [("d", "c2")]
    twice = [debit("d1", "A", 1), debit("d2", "A", 1), credit("c1", "B", 1), credit("c2", "B", 1)]
    assert len({i for pair in ids(detect_pairs(twice)) for i in pair}) == 4


def test_user_decisions_are_respected():
    assert detect_pairs([debit("d", "A", 1, transfer_source="manual"), credit("c", "B", 1)]) == []
    assert is_pairable(debit("d", "A", 1, is_transfer=True, transfer_source="manual"))
    assert not is_pairable(debit("d", "A", 1, is_transfer=True, transfer_pair_id="x", transfer_source="auto"))


def test_two_users_pair_only_when_both_accounts_are_shared():
    def rows(a, b, day=1):
        return [debit("d", "A", 1, user_id="u1", shared=a), credit("c", "B", day, user_id="u2", shared=b)]

    assert len(detect_pairs(rows(True, True))) == 1
    for a, b in ((False, True), (True, False)):
        assert detect_pairs(rows(a, b)) == [] and suggest(rows(a, b))[0] == []
    assert detect_pairs(rows(True, True, day=4)) == [] and len(suggest(rows(True, True, day=4))[0]) == 1


def test_single_suggestions_come_from_names_and_self_transfers():
    gauri = NameHint("Gauri Vivek Ballal", "member")
    rows = [
        credit("a", "A", 1, payee="GAURI VIVEK BALLAL"),
        credit("b", "A", 2, 7, payee="GAURI VIVEK BALLAL", is_transfer=True, transfer_source="manual"),
        debit("x", "A", 9, 1234, payee="NEFT to own account"),
        debit("y", "A", 10, 77, payee="Swiggy"),
    ]
    assert [(r.id, hint) for r, hint in suggest(rows, [gauri])[1]] == [("a", gauri), ("x", None)]
    assert looks_like_self_transfer("FUND TRANSFER SELF TRANSFER") and not looks_like_self_transfer("UPI/Swiggy")


@pytest.mark.parametrize(
    "payee, found",
    [("GAURI VIVEK BALLAL", True), ("UPI/Gauri V Ballal/okaxis", True), ("Vivek Traders", False), ("Gauri Stores", False)],
)
def test_name_hint(payee, found):
    assert bool(match_name_hint(payee, None, [NameHint("Gauri Vivek Ballal", "member")])) is found

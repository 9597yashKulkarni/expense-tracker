from pathlib import Path

import pytest
import requests

from expenses.http import ApiError
from expenses.investments import amfi
from expenses.investments.broker import parse_broker_rows, parse_broker_workbook
from expenses.investments.cas import detect_cas_type, parse_cas_text, solve_holding_numbers
from expenses.investments.common import import_key_for, is_isin, normalize_name, parse_date, parse_number
from expenses.investments.holdings_import import plan_holdings
from expenses.models import Holding
from expenses.parsers.pdf_text import extract_layout_text
from expenses.parsers.spreadsheet import read_sheets

FILES = Path(__file__).parent / "investment_files"
PASSWORD = "ABCDE1234F01011990"


def text(name):
    return (FILES / name).read_text("utf-8")


def broker_file(name):
    result = parse_broker_workbook(read_sheets((FILES / name).read_bytes())[0], "2024-04-01")
    return result, {h.isin or h.name: h for h in result["holdings"]}


@pytest.mark.parametrize(
    "raw, value",
    [("1,23,456.70", 123456.7), ("Rs. 2850.40", 2850.4), ("₹ 1,45,000", 145000), ("(1,200.50)", -1200.5), ("--", None), ("N.A.", None), (42, 42)],
)
def test_parse_number(raw, value):
    assert parse_number(raw) == value


def test_identity_helpers():
    assert [parse_date(d) for d in ("31-Mar-2024", "5 Apr 2023", "31/03/2024")] == ["2024-03-31", "2023-04-05", "2024-03-31"]
    assert is_isin("INF846K01131") and not is_isin("INTELLIGENCE")
    assert normalize_name("Axis Bluechip Fund - Regular (G)") == "axis bluechip fund regular"
    assert import_key_for("mutual_fund", "INF846K01131", "x", folio="9101 2345 / 12") == "INF846K01131|91012345/12"
    assert import_key_for("stock", None, "x", symbol="infy") == "sym:INFY"
    assert import_key_for("stock", None, "Some Co. Ltd") == "name:some co ltd"


def test_cams_statement():
    result = parse_cas_text(text("cams_cas.txt"))
    assert (result.type, result.period_to) == ("cams_kfintech", "2024-03-31")
    axis, redeemed, parag = result.holdings
    assert (axis.isin, axis.name) == ("INF846K01131", "Axis Bluechip Fund - Regular Growth")
    assert (axis.broker, axis.folio) == ("Axis Mutual Fund", "91012345678/12")
    assert (axis.quantity, axis.unit_price, axis.cost_value, axis.market_value) == (1706.478, 73.51, 100000, 125446.64)
    assert axis.import_key == "INF846K01131|91012345678/12"
    assert (redeemed.isin, redeemed.quantity, redeemed.cost_value) == ("INF846K01W80", 0, None)
    assert (parag.broker, parag.quantity, parag.unit_price) == ("Parag Parikh Mutual Fund", 1000.5, 71.46)


def test_depository_statement():
    result = parse_cas_text(text("nsdl_cas.txt"))
    assert result.type == "nsdl_cdsl" and len(result.holdings) == 6
    by = {h.isin: h for h in result.holdings}
    reliance = by["INE002A01018"]
    assert (reliance.quantity, reliance.unit_price, reliance.market_value) == (10, 2450.5, 24505)
    assert (reliance.broker, reliance.folio) == ("ZERODHA BROKING LIMITED", "IN30047612345678")
    assert by["INF204KB14I2"].holding_type == "etf" and by["IN0020210012"].holding_type == "bond"
    assert by["INE040A01034"].folio == "1208160099887766"
    fund = by["INF846K01131"]
    assert (fund.section, fund.quantity, fund.cost_value) == ("mf", 1706.478, 100000)


def test_unrecognised_statement():
    assert detect_cas_type("hello world") == "unknown"
    result = parse_cas_text("Account statement\nsome random bank text 123")
    assert result.holdings == [] and result.warnings


def test_solve_holding_numbers():
    assert solve_holding_numbers([10, 0, 0, 0, 10, 2450.5, 24505])[:3] == (10, 2450.5, 24505)
    assert solve_holding_numbers([1706.478, 58.6, 100000, 73.51, 125446.64, 25446.64, 12.4]) == (1706.478, 73.51, 125446.64, 100000)
    assert solve_holding_numbers([3, 7]) is None


def test_broker_files():
    result, by = broker_file("zerodha_holdings.csv")
    assert result["broker"] == "zerodha" and len(by) == 3
    assert (by["INFY"].quantity, by["INFY"].unit_price, by["INFY"].cost_value) == (10, 1520.25, 14505)
    assert by["NIFTYBEES"].holding_type == "etf"

    result, by = broker_file("zerodha_console.csv")
    assert (by["INE009A01021"].quantity, by["INE009A01021"].cost_value) == (12, 17406)
    assert any("Pledged" in w for w in result["warnings"])

    result, by = broker_file("groww_holdings.csv")
    tcs = by["INE467B01029"]
    assert (result["broker"], result["skipped"], len(by)) == ("groww", 1, 2)
    assert (tcs.quantity, tcs.cost_value, tcs.unit_price, tcs.market_value) == (4, 14002, 3900, 15600)

    (only,) = broker_file("generic_holdings.csv")[1].values()
    assert (only.quantity, only.unit_price, only.cost_value) == (1000, 2850.4, None)


def test_broker_header_synonyms_and_hint():
    rows = [
        ["Stock Symbol", "Company Name", "ISIN Code", "Qty", "Average Cost Price", "Current Market Price", "Value At Cost", "Value At Market Price"],
        ["ASIANPAINT", "ASIAN PAINTS LTD", "INE021A01026", 10, 2800, 2850.4, 28000, 28504],
    ]
    result = parse_broker_rows(rows, "2024-04-01")
    assert (result["broker"], result["holdings"][0].name, result["holdings"][0].cost_value) == ("icici_direct", "ASIAN PAINTS LTD", 28000)
    assert parse_broker_rows(rows, "2024-04-01", "upstox")["broker"] == "upstox"
    assert parse_broker_rows([["a", "b"], [1, 2]], "2024-04-01") is None


def test_combined_sheet_is_not_counted_twice():
    head = ["Symbol", "ISIN", "Quantity Available", "Average Price", "Previous Closing Price"]
    infy, fund = ["INFY", "INE009A01021", 10, 1400, 1500], ["AXIS BLUECHIP", "INF846K01131", 100.5, 50, 73.5]
    sheets = [("Equity", [head, infy]), ("Mutual Funds", [head, fund]), ("Combined", [head, infy, fund])]
    assert [h.holding_type for h in parse_broker_workbook(sheets, "2024-04-01")["holdings"]] == ["stock", "mutual_fund"]


def test_nav_file_both_layouts():
    old = amfi.parse_nav_file(text("amfi_navall.txt"))
    assert (old.count, old.as_of, old.by_isin["INF846K01131"].nav) == (3, "2024-03-28", 74.25)
    assert old.match("INF879O01027", "whatever").nav == 72.01
    assert old.match("INF000000000", "Parag Parikh Flexi Cap Fund - Direct Plan - Growth") is None
    assert old.match(None, "PARAG PARIKH FLEXI CAP FUND - DIRECT PLAN - GROWTH").nav == 72.01
    new = amfi.parse_nav_file(text("amfi_navall_v2.txt"))
    assert (new.count, new.as_of) == (3, "2026-10-23")
    assert new.by_isin["INF846K01131"].name == "Axis ELSS- Tax Saver Fund - Regular Plan - Growth Option"
    assert new.match(None, "Axis Children's Fund - Direct Plan - Growth").nav == 28.6173


@pytest.fixture
def amfi_site(monkeypatch):
    """Replaces the download; `site.reply` is (status, text) or an exception."""

    class Site:
        reply, calls = (200, text("amfi_navall.txt")), 0

        def get(self, url, **_):
            self.calls += 1
            if isinstance(self.reply, Exception):
                raise self.reply
            response = requests.Response()
            response.status_code, response._content = self.reply[0], self.reply[1].encode()
            return response

    site = Site()
    monkeypatch.setenv("AMFI_NAV_URL", "http://example.invalid/NAVAll.txt")
    monkeypatch.setattr(amfi.requests, "get", site.get)
    amfi.clear_cache()
    yield site
    amfi.clear_cache()


def test_nav_download_is_cached(amfi_site):
    assert [amfi.load_nav_text()[1], amfi.load_nav_text()[1], amfi.load_nav_text(force=True)[1]] == [False, True, False]
    assert amfi_site.calls == 2


@pytest.mark.parametrize(
    "reply, message",
    [(requests.ConnectionError(), "Could not reach AMFI"), ((503, ""), "HTTP 503"), ((200, "<html>blocked</html>"), "unexpected response")],
)
def test_nav_download_errors(amfi_site, reply, message):
    amfi_site.reply = reply
    with pytest.raises(amfi.AmfiUnavailable, match=message):
        amfi.load_nav_text()


def test_import_plan():
    fund = parse_cas_text(text("cams_cas.txt")).holdings[0]

    def stored(**changes):
        same = dict(import_key=fund.import_key, isin=fund.isin, name="x", quantity=fund.quantity, unit_price_inr=fund.unit_price)
        same.update(cost_value_inr=fund.cost_value, as_of_date="2024-03-31", price_as_of="2024-03-31")
        return Holding(**{**same, **changes})

    def plan(existing, as_of="2024-03-31"):
        return plan_holdings(existing, [fund], as_of)[0]

    assert plan([]).action == "new"
    assert plan([stored()]).action == "unchanged"
    changed = plan([stored(quantity=1)], "2024-04-30")
    assert (changed.action, changed.price_usable) == ("update", True)
    assert plan([stored(quantity=1)], "2024-01-31").action == "skipped"
    newer_price = plan([stored(quantity=1, unit_price_inr=80, price_as_of="2024-05-01")])
    assert (newer_price.action, newer_price.price_usable) == ("update", False)
    typed = Holding(name="My MF", symbol_or_isin=fund.isin, quantity=1)
    assert plan([typed]).existing is typed


def test_password_protected_pdf():
    data = (FILES / "cas_protected.pdf").read_bytes()
    for password, code in ((None, "PDF_PASSWORD_REQUIRED"), ("wrong", "PDF_PASSWORD_INCORRECT")):
        with pytest.raises(ApiError) as e:
            extract_layout_text(data, password)
        assert (e.value.status, e.value.extra["code"]) == (422, code)
    (holding,) = parse_cas_text(extract_layout_text(data, PASSWORD)).holdings
    assert (holding.isin, holding.quantity, holding.cost_value) == ("INF846K01131", 1706.478, 100000)


# ---- endpoints ----


def test_cas_import_twice_changes_nothing(user):
    def send(**form):
        with (FILES / "cas_protected.pdf").open("rb") as f:
            return user.upload("/investments/import/cas", f, password=PASSWORD, **form)

    assert send(dryRun="true")["accounts"][0]["willCreate"] is True
    assert user.get("/holdings") == []
    assert send()["counts"]["inserted"] == 1
    assert send()["counts"] == {"found": 1, "inserted": 0, "updated": 0, "unchanged": 1, "skipped": 0}
    (holding,) = user.get("/holdings")
    assert (holding["quantity"], holding["costValueInr"]) == (1706.478, 100000)


def test_refresh_prices(user, amfi_site):
    account = user.account("Funds", kind="mf", purpose="investment")
    for isin, name in (("INF846K01131", "Axis"), ("INF000000001", "Gone")):
        user.post("/holdings", {"accountId": account, "name": name, "symbolOrIsin": isin, "quantity": 10}, 201)
    result = user.post("/investments/refresh-prices")
    assert (result["updated"], result["notFound"], result["asOf"]) == (1, ["Gone"], "2024-03-28")
    assert user.get("/investments/summary")["totalValueInr"] == 742.5
    amfi_site.reply = requests.ConnectionError()
    assert user.post("/investments/refresh-prices", {"force": True}, 502)["code"] == "AMFI_UNAVAILABLE"

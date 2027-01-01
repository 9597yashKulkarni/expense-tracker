import pytest

from expenses.parsers.balance_chain import resolve_tail, suffix_amount_candidates
from expenses.parsers.bank_formats import detect_banks
from expenses.parsers.email_alert import parse_email_alerts
from expenses.parsers.narration import payee_from_narration
from expenses.parsers.row_utils import normalize_date, parse_amount
from expenses.parsers.scb import extract_from_movement, extract_txn_and_balance
from expenses.parsers.statement import parse_statement_text

from . import statements as st

HDFC_HEAD = """HDFC BANK LIMITED
Date Narration Chq./Ref.No. Value Dt Withdrawal Amt. Deposit Amt. Closing Balance
"""


def brief(rows):
    return [(r["amount"], r["direction"], r["balance"], r["confidence"]) for r in rows]


@pytest.mark.parametrize("glued", [False, True], ids=["spaced", "glued"])
@pytest.mark.parametrize(
    "render, options",
    [
        (st.hdfc, {}),
        (st.hdfc, {"wrap": "tail"}),
        (st.hdfc, {"wrap": "head"}),
        (st.hdfc, {"page_every": 3}),
        (st.icici, {"layout": "B"}),
        (st.icici, {"layout": "A"}),
        (st.icici, {"page_every": 4}),
        (st.sbi, {}),
        (st.sbi, {"text_date": False}),
        (st.axis, {}),
        (st.kotak, {}),
    ],
)
def test_every_bank_layout_is_read_exactly(render, options, glued):
    result = parse_statement_text(render(st.OPENING, st.ITEMS, glued=glued, **options))
    expected = st.with_balances(st.OPENING, st.ITEMS)
    bank, summary = render.__name__, result["summary"]
    assert result["bank"] == summary["bank"] == bank
    assert [r["bookedAt"] for r in result["rows"]] == [i[0] for i in expected]
    assert brief(result["rows"]) == [(i[2], i[3], i[5], "chain") for i in expected]
    assert all(r["bank"] == bank and len(r["rawText"]) > 5 for r in result["rows"])
    assert summary["balanceChecked"] == len(expected) and summary["reconciles"] is True
    assert (summary["openingBalance"], summary["closingBalance"]) == (st.OPENING, expected[-1][5])


def test_without_opening_row_only_the_first_row_is_unchecked():
    rows = parse_statement_text(st.icici(st.OPENING, st.ITEMS, opening_row=False))["rows"]
    assert [r["confidence"] for r in rows] == ["column"] + ["chain"] * (len(st.ITEMS) - 1)
    assert [r["amount"] for r in rows] == [i[2] for i in st.ITEMS]


def test_glued_amount_is_resolved_by_the_balance_not_by_its_shape():
    # 1,500.00 glued to a date ending in 22 also looks like 221,500.00
    r = resolve_tail("UPI-X-309012345678 03/04/221,500.0098,500.00", 100000)
    assert (r.amount, r.balance, r.direction, r.method) == (1500, 98500, "debit", "chain")


def test_unreadable_amount_uses_the_balance_movement():
    r = resolve_tail("SOME NARRATION WITHOUT AMOUNT COLUMN98,765.43", 100000)
    assert (r.method, r.amount, r.direction) == ("movement", 1234.57, "debit")


def test_printed_amount_that_disagrees_with_the_balance_is_reported():
    r = resolve_tail("UPI-X 500.00 90,000.00", 100000)
    assert (r.method, r.amount) == ("printed", 500)


def test_amounts_are_never_capped():
    text = st.axis(1000, [("2023-04-01", "RTGS CR-HDFC0000001-BIG CLIENT LTD", 98765432.1, "credit", "")])
    assert parse_statement_text(text)["rows"][0]["amount"] == 98765432.1


def test_amount_candidates():
    found = [c.raw for c in suffix_amount_candidates("REF 03/04/221,500.00")]
    assert found[0] == "1,500.00" and "221,500.00" in found
    assert not any(c.raw.startswith("0") for c in suffix_amount_candidates("X0.009,500.00"))


def test_detect_banks():
    hdfc = detect_banks(HDFC_HEAD)[0]
    assert (hdfc["bank"], hdfc["brand"], hdfc["header"]) == ("hdfc", True, True)
    axis = detect_banks("Tran Date Chq No Particulars Debit Credit Balance Init. Br")[0]
    assert (axis["bank"], axis["brand"]) == ("axis", False)
    assert detect_banks("Date Description Debit Credit Balance") == []
    assert detect_banks(HDFC_HEAD + "NEFT-SBIN0001-X")[0]["bank"] == "hdfc"


@pytest.mark.parametrize(
    "narration, payee",
    [
        ("UPI-SWIGGY-SWIGGY@ICICI-ICIC0000001-309012345678-ORDER", "SWIGGY"),
        ("UPI/309012345678/Payment from Ph/rahul@ybl/State Bank", "rahul"),
        ("TO TRANSFER-UPI/DR/309012345678/SWIGGY/YESB/swiggy@yesb/Pay", "SWIGGY"),
        ("UPI/P2A/309012345678/RAHUL SHARMA/HDFC Bank", "RAHUL SHARMA"),
        ("NEFT CR-ICIC0000104-AMDOCS DEVELOPMENT CENTRE INDIA-YASH-ICICN123", "AMDOCS DEVELOPMENT CENTRE INDIA"),
        ("IMPS-309812345678-RAHUL SHARMA-HDFC-XXXXXXXX5678-RENT", "RAHUL SHARMA"),
        ("ACH D- GROWW PAY SERVICES-123456789", "GROWW PAY SERVICES"),
        ("POS 416021XXXXXX1234 RELIANCE RETAIL LTD", "RELIANCE RETAIL LTD"),
        ("ATM-NFS CASH WITHDRAWAL 416021XXXXXX1234", "ATM withdrawal"),
    ],
)
def test_payee_from_narration(narration, payee):
    assert payee_from_narration(narration) == payee


def test_value_date_on_its_own_line_does_not_start_a_row():
    rows = parse_statement_text(
        HDFC_HEAD
        + """01/04/23UPI-SWIGGY-SWIGGY@ICICI-ICIC0000001-
309012345678-ORDER
0000309012345678
01/04/23 450.00 1,23,006.78
03/04/23NEFT CR-ICIC0000104-AMDOCS-YASH-N1
03/04/23 1,85,000.00 3,08,006.78
"""
    )["rows"]
    assert [b[:3] for b in brief(rows)] == [(450, "debit", 123006.78), (185000, "credit", 308006.78)]
    assert rows[0]["payee"] == "SWIGGY" and rows[1]["confidence"] == "chain"


def test_unreadable_row_leaves_its_neighbours_intact():
    rows = parse_statement_text(
        HDFC_HEAD
        + """01/04/23 OPENING BALANCE 1,00,000.00
02/04/23UPI-CAFE-CAFE@OKAXIS-UTIB0000001-111122223333-X98,765.43
03/04/23UPI-SHOP-SHOP@OKAXIS-UTIB0000001-111122223334-Y 03/04/23 500.00 98,265.43
"""
    )["rows"]
    assert brief(rows) == [(1234.57, "debit", 98765.43, "movement"), (500, "debit", 98265.43, "chain")]


def test_overdrawn_balance_keeps_the_chain():
    rows = parse_statement_text(
        """Kotak Mahindra Bank
Date Narration Chq/Ref No. Withdrawal (Dr)/ Deposit (Cr) Balance
01-04-2023 Opening balance 1,000.00(Cr)
02-04-2023 UPI/SHOP/1 1,500.00(Dr) 500.00(Dr)
03-04-2023 SALARY 2,000.00(Cr) 1,500.00(Cr)
"""
    )["rows"]
    assert brief(rows) == [(1500, "debit", -500, "chain"), (2000, "credit", 1500, "chain")]


def test_branding_without_a_header_needs_a_verified_chain():
    text = st.axis(st.OPENING, st.ITEMS)
    result = parse_statement_text("\n".join(s for s in text.split("\n") if not s.startswith("Tran Date")))
    assert result["bank"] == "axis" and len(result["rows"]) == len(st.ITEMS)
    assert result["summary"]["detectedBy"]["tableHeader"] is False


def test_unrelated_text_is_not_a_statement():
    result = parse_statement_text("Invoice 01/04/2023\nTotal due 1,200.00\nThanks")
    assert (result["rows"], result["bank"]) == ([], "unknown")


def test_upload_summary():
    s = parse_statement_text(st.hdfc(st.OPENING, st.ITEMS))["summary"]
    assert (s["bankLabel"], s["confidence"], s["warnings"]) == ("HDFC Bank", "high", [])
    assert (s["firstDate"], s["lastDate"]) == ("2023-04-01", "2023-04-28")
    assert s["debits"]["count"] + s["credits"]["count"] == s["parsed"] == len(st.ITEMS)


def test_lines_without_a_table_fall_back_to_the_bank_rules():
    sbi = parse_statement_text(
        "State Bank of India\nAccount Statement\n24-10-2026 UPI-SWIGGY 450.00 Dr\n"
        "23-10-2026 NEFT SALARY 85000.00 Cr\n22-10-2026 ATM CASH 2000.00 Dr\n21-10-2026 IMPS RENT 15000.00 Dr\n"
    )
    assert sbi["bank"] == "sbi"
    assert [r["direction"] for r in sbi["rows"]] == ["debit", "credit", "debit", "debit"]
    axis = parse_statement_text(
        "Axis Bank\n01/10/2026 UPI ZOMATO Rs. 320.00 debited\n02/10/2026 NEFT credited Rs. 5000.00\n"
        "03/10/2026 POS AMAZON Rs. 1299.50 debited\n"
    )
    assert axis["bank"] == "axis" and len(axis["rows"]) == 3


# ---- Standard Chartered ----


@pytest.mark.parametrize(
    "text, previous, amount",
    [
        ("NACH DR IW:SCBL003600120,550.00244,289.47", 264839.47, 20550),
        ("NACH DR IW:SCBL003600120,550.00244,289.47", None, 20550),
        ("PURCHASE RELIANCE RETAIL LTDPUNE6160216869829,066.88223,502.59", 232819.47, 9066.88),
        ("ATM WITHDRAWAL32562,500.00221,002.59", 223502.59, 2500),
    ],
)
def test_scb_amount_glued_to_a_reference(text, previous, amount):
    assert extract_txn_and_balance(text, previous)[0] == amount


def test_scb_amount_that_does_not_fit_the_balance_is_refused():
    assert extract_txn_and_balance("NACH DR IW:SCBL003600120,550.00244,289.47", 100000) is None
    assert extract_from_movement("UPI/1/CAFE8,766.00", 10000)[:2] == (1234, 8766)
    assert extract_from_movement("UPI/1/CAFE8,766.00", None) is None


def test_scb_statement():
    result = parse_statement_text(st.SCB)
    assert result["bank"] == "scb"
    assert [(r["amount"], r["direction"]) for r in result["rows"]] == [
        (100, "debit"),
        (20550, "debit"),
        (112275, "credit"),
    ]


# ---- cells and emails ----


@pytest.mark.parametrize(
    "raw, day",
    [
        ("24/10/2026", "2026-10-24"),
        ("2026-10-01", "2026-10-01"),
        ("02 Jun 2026", "2026-06-02"),
        ("01-Apr-2023", "2023-04-01"),
        ("Apr 1, 2023", "2023-04-01"),
        ("2023-04-01T00:00:00.000Z", "2023-04-01"),
        ("01/04/23", "2023-04-01"),
        ("nonsense", None),
    ],
)
def test_normalize_date(raw, day):
    assert normalize_date(raw) == day


def test_parse_amount():
    assert (parse_amount("1,234.50"), parse_amount("₹ 450")) == (1234.5, 450)


def test_email_alert():
    row = parse_email_alerts("Debit Alert\nRs. 450.00 debited on 24-10-2026 UPI-Swiggy VPA: swiggy@upi")[0]
    assert (row["amount"], row["direction"], row["bookedAt"]) == (450, "debit", "2026-10-24")

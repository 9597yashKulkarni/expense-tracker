import io
from datetime import date, datetime

import openpyxl
import pytest

from expenses.parsers.reparse_row import balance_candidates_from_raw, infer_parser_bank, rederive_row
from expenses.parsers.row_utils import classify_header, rows_from_table
from expenses.parsers.spreadsheet import parse_spreadsheet
from expenses.parsers.statement import parse_statement_text
from expenses.services.dedupe import dedupe_key
from expenses.services.reparse import assign_dedupe_key, evaluate_row

from . import statements as st

NODE_KEY = "4ee9f555e3a35f09d3e36b13b3b23d2c"


def brief(rows):
    return [(r["bookedAt"], r["amount"], r["direction"]) for r in rows]


def workbook(cells):
    book, out = openpyxl.Workbook(), io.BytesIO()
    for row in cells:
        book.active.append(row)
    book.save(out)
    return out.getvalue()


@pytest.mark.parametrize(
    "header, role",
    [
        ("Withdrawal Amt.", "withdrawal"),
        ("Deposit Amt.", "deposit"),
        ("Closing Balance", "balance"),
        ("Chq./Ref.No.", "ref"),
        ("Value Dt", "valueDate"),
        ("Narration", "payee"),
        ("Withdrawal Amount (INR)", "withdrawal"),
        ("Balance (INR)", "balance"),
        ("Transaction Remarks", "payee"),
        ("Txn Date", "date"),
        ("Debit", "withdrawal"),
        ("Credit", "deposit"),
        ("Particulars", "payee"),
        ("Withdrawal(Dr)/Deposit(Cr)", "combined"),
        ("Dr/Cr", "direction"),
        ("Init. Br", None),
        ("S No.", None),
    ],
)
def test_classify_header(header, role):
    assert classify_header(header) == role


TABLES = {
    "amount column": (
        [["Date", "Amount", "Description"], ["01/10/2026", "500", "Groceries"]],
        [("2026-10-01", 500, "debit")],
    ),
    "hdfc with title rows": (
        [
            ["HDFC BANK Ltd.", "", "", "", "", "", ""],
            ["Date", "Narration", "Chq./Ref.No.", "Value Dt", "Withdrawal Amt.", "Deposit Amt.", "Closing Balance"],
            ["01/04/23", "UPI-SWIGGY", "0000309012345678", "01/04/23", "450.00", "", "1,23,006.78"],
            ["03/04/23", "NEFT CR-AMDOCS", "N1", "03/04/23", "", "1,85,000.00", "3,08,006.78"],
        ],
        [("2023-04-01", 450, "debit"), ("2023-04-03", 185000, "credit")],
    ),
    "icici with zeros": (
        [
            ["S No.", "Value Date", "Transaction Date", "Transaction Remarks", "Withdrawal Amount (INR)", "Deposit Amount (INR)", "Balance (INR)"],
            [1, "01/04/2023", "01/04/2023", "UPI/309/x", 450, 0, 1000],
            [2, "02/04/2023", "02/04/2023", "SALARY", 0, 5000, 6000],
        ],
        [("2023-04-01", 450, "debit"), ("2023-04-02", 5000, "credit")],
    ),
    "kotak markers": (
        [
            ["Date", "Narration", "Chq/Ref No.", "Withdrawal (Dr)/ Deposit (Cr)", "Balance"],
            ["01-04-2023", "UPI/SWIGGY", "309", "450.00(Dr)", "1,23,006.78(Cr)"],
            ["03-04-2023", "SALARY", "1", "1,85,000.00(Cr)", "3,08,006.78(Cr)"],
        ],
        [("2023-04-01", 450, "debit"), ("2023-04-03", 185000, "credit")],
    ),
    "dr/cr column": (
        [["Date", "Description", "Amount", "Dr/Cr"], ["01/04/2023", "Rent", "15,000.00", "Dr"], ["02/04/2023", "Refund", "500.00", "Cr"]],
        [("2023-04-01", 15000, "debit"), ("2023-04-02", 500, "credit")],
    ),
    "amount from the balance": (
        [
            ["Date", "Narration", "Closing Balance", "Withdrawal Amt.", "Deposit Amt."],
            ["01/04/23", "Opening", "1000.00", "", ""],
            ["02/04/23", "Something", "750.00", "", ""],
            ["03/04/23", "Something else", "1,750.00", "", ""],
        ],
        [("2023-04-02", 250, "debit"), ("2023-04-03", 1000, "credit")],
    ),
}  # fmt: skip


@pytest.mark.parametrize("name", TABLES)
def test_rows_from_table(name):
    cells, expected = TABLES[name]
    assert brief(rows_from_table(cells)) == expected


KOTAK = [
    ["Kotak Mahindra Bank", "", "", "", ""],
    ["Date", "Narration", "Chq/Ref No.", "Withdrawal (Dr)/ Deposit (Cr)", "Balance"],
    [date(2023, 4, 1), "UPI/SWIGGY", "309", "450.00(Dr)", "1,23,006.78(Cr)"],
    [datetime(2023, 4, 3, 18, 30), "SALARY", "1", "1,85,000.00(Cr)", "3,08,006.78(Cr)"],
]
HDFC_CSV = (
    "HDFC BANK Ltd.\nDate,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance\n"
    '01/04/23,CAFÉ ☕,309,01/04/23,450.00,,"1,23,006.78"\n'
    '03/04/23,NEFT CR-AMDOCS,N1,03/04/23,,"1,85,000.00","3,08,006.78"\n'
)


@pytest.mark.parametrize("data, bank, fmt", [(workbook(KOTAK), "kotak", "xlsx"), (HDFC_CSV.encode(), "hdfc", "csv")])
def test_real_files(data, bank, fmt):
    result = parse_spreadsheet(data)
    assert (result["bank"], result["summary"]["format"]) == (bank, fmt)
    assert brief(result["rows"]) == [("2023-04-01", 450, "debit"), ("2023-04-03", 185000, "credit")]


def test_other_text_formats():
    assert parse_spreadsheet(HDFC_CSV.encode())["rows"][0]["payee"] == "CAFÉ ☕"
    html = "<html><table><tr><th>Date</th><th>Description</th><th>Debit</th><th>Credit</th></tr><tr><td>01/04/2023</td><td>Tea &amp; snacks</td><td>1,050.00</td><td></td></tr></table></html>"
    row = parse_spreadsheet(html.encode())["rows"][0]
    assert (row["bookedAt"], row["amount"], row["payee"]) == ("2023-04-01", 1050, "Tea & snacks")


# ---- reading stored rows again ----


@pytest.mark.parametrize(
    "render, options",
    [
        (st.hdfc, {"glued": True, "wrap": "tail"}),
        (st.hdfc, {}),
        (st.icici, {"glued": True}),
        (st.icici, {"layout": "A"}),
        (st.sbi, {"glued": True}),
        (st.axis, {"glued": True}),
        (st.kotak, {"glued": True}),
    ],
)
def test_stored_rows_read_the_same_again(render, options):
    rows = parse_statement_text(render(st.OPENING, st.ITEMS, **options))["rows"]
    for before, r in zip([None, *rows], rows):
        again = rederive_row(r["bank"], "statement", r["rawText"], r["prevBalance"])
        assert again["ok"] and again["trusted"]
        for field in ("amount", "direction", "bookedAt", "payee", "balance"):
            assert again.get(field) == r.get(field)
        if before:
            assert r["prevBalance"] in balance_candidates_from_raw(r["bank"], before["rawText"])


def test_without_a_previous_balance_the_result_is_not_trusted():
    row = parse_statement_text(st.icici(st.OPENING, st.ITEMS))["rows"][2]
    again = rederive_row("icici", "statement", row["rawText"])
    assert again["ok"] and not again["trusted"]


def test_spreadsheet_row_is_read_again_from_its_raw_text():
    raw = rows_from_table(TABLES["hdfc with title rows"][0])[0]["rawText"]
    again = rederive_row("excel", "statement", raw)
    assert (again["amount"], again["direction"], again["trusted"]) == (450, "debit", True)
    assert infer_parser_bank(None, "statement", raw) == "excel"


@pytest.fixture
def scb():
    return parse_statement_text(st.SCB)["rows"]


def stored(**changes):
    row = dict.fromkeys(("note", "raw_text", "category_id", "parser_bank", "parser_version", "prev_balance", "prev_raw"))
    row.update(id="r1", account_id="a1", booked_at="2026-06-06", amount=120550, direction="debit")
    row.update(payee="Indian Bank (NACH)", source="statement", dedupe_key="old", needs_review=True)
    return {**row, **changes}


def test_misread_amount_is_corrected(scb):
    ev = evaluate_row(stored(raw_text=scb[1]["rawText"], prev_raw=scb[0]["rawText"]))
    assert (ev["status"], ev["fields"], ev["new"]["amount"]) == ("change", ["amount"], 20550)


def test_correct_row_is_only_stamped(scb):
    row = stored(raw_text=scb[1]["rawText"], prev_raw=scb[0]["rawText"], amount=20550, payee=scb[1]["payee"])
    ev = evaluate_row(row)
    assert (ev["status"], ev["stamp"][0]) == ("unchanged", "scb")


def test_rows_that_cannot_be_verified_are_skipped(scb):
    assert evaluate_row(stored(raw_text=scb[1]["rawText"]))["reason"] == "unverified"
    assert evaluate_row(stored(raw_text="Lunch with team"))["reason"] == "no_reparse_support"


def test_payee_can_be_left_alone(scb):
    row = stored(raw_text=scb[1]["rawText"], prev_raw=scb[0]["rawText"], amount=20550, payee="My own label")
    assert evaluate_row(row, include_payee=False)["status"] == "unchanged"
    assert evaluate_row(row)["fields"] == ["payee"]


def test_email_rows_keep_their_date():
    raw = "Rs. 450.00 debited on 24-10-2026 UPI-Swiggy VPA: swiggy@upi"
    ev = evaluate_row(stored(source="email", amount=4500, payee="swiggy@upi", booked_at="2026-10-25", raw_text=raw))
    assert (ev["new"]["amount"], ev["new"]["bookedAt"]) == (450, "2026-10-25")


def test_dedupe_key_of_a_corrected_row():
    new = {"bookedAt": "2026-06-06", "amount": 20550, "direction": "debit", "payee": "Indian Bank (NACH)"}
    row = {"id": "x", "account_id": "acc", "raw_text": "RAW-X"}
    base, second = dedupe_key("u1", "acc", new), dedupe_key("u1", "acc", new, 1)
    assert len(base) == 32 and base != second
    assert assign_dedupe_key("u1", row, new, {}) == {"key": base}
    assert assign_dedupe_key("u1", row, new, {base: ("x", "RAW-X")}) == {"key": base}
    assert assign_dedupe_key("u1", row, new, {base: ("other", "RAW-OTHER")}) == {"key": second}
    collision = assign_dedupe_key("u1", row, new, {base: ("other", "RAW-X")})["collision"]
    assert (collision["reason"], collision["conflictsWith"]) == ("duplicate", "other")


def test_dedupe_key_matches_the_one_the_node_api_stored():
    row = {"bookedAt": "2026-01-01", "amount": 10.0, "direction": "debit", "payee": "X"}
    assert dedupe_key("u", "a", row) == NODE_KEY

"""Statements of banks without their own parser, locked files, and rows that need the user."""

import io
import json

import openpyxl
import pytest
from msoffcrypto.format.ooxml import OOXMLFile

from expenses.models import Transaction
from expenses.parsers.pdf_text import read_statement_pdf
from expenses.parsers.scb import parse_scb_statement
from expenses.parsers.statement import parse_statement_pdf

from .make_pdf import make_pdf

# date, narration, withdrawal, deposit, balance
ROWS = [
    ("01/04/2026", "UPI/412345678901/SWIGGY/x@ybl", "450.50", "", "9,549.50"),
    ("02/04/2026", "SALARY ACME LTD", "", "85,000.00", "94,549.50"),
    ("05/04/2026", "HOUSE RENT APRIL", "18,000.00", "", "76,549.50"),
    ("09/04/2026", "BIGBASKET", "2,300.00", "", "74,249.50"),
    ("12/04/2026", "UBER TRIP", "640.00", "", "73,609.50"),
]
AMOUNTS = [(450.5, "debit"), (85000, "credit"), (18000, "debit"), (2300, "debit"), (640, "debit")]
USUAL = ["Date", "Particulars", "Withdrawals", "Deposits", "Balance"]
X = {"Date": 40, "Particulars": 110, "Withdrawals": 330, "Deposits": 420, "Balance": 510}


def right(x, text, width=45):
    return x + width - 4.45 * len(text)


def statement(rows=ROWS, titles=USUAL, order=(0, 1, 2, 3, 4), wrap=False, password=None, name="Sahyadri Co-op Bank"):
    xs = [X[c] for c in USUAL]
    items = [(40, 760, name), (40, 745, "Account 0012345")]
    items += [(x, 700, t) for x, t in zip(xs, titles) if t]
    y = 680
    for row in rows:
        for x, col in zip(xs, order):
            if row[col]:
                items.append((right(x, row[col]) if col >= 2 else x, y, row[col]))
        if wrap:
            y -= 10
            items.append((xs[order.index(1)], y, "REF NOTE"))
        y -= 16
    return make_pdf([items], password)


def read(data, columns=None):
    return parse_statement_pdf(read_statement_pdf(data), columns)


def amounts(parsed):
    return [(r["amount"], r["direction"]) for r in parsed["rows"]]


def upload(name, data):
    f = io.BytesIO(data)
    f.name = name
    return f


@pytest.mark.parametrize(
    "options",
    [
        {},
        {"wrap": True},
        {"rows": ROWS[::-1]},
        {"order": (0, 4, 2, 3, 1), "titles": ["Txn Date", "Balance", "Debit", "Credit", "Description"]},
        {"titles": ["Date", "Details", "Dr", "Cr", "Bal"]},
    ],
    ids=["usual", "wrapped narration", "newest first", "balance not last", "short titles"],
)
def test_unknown_bank(options):
    parsed = read(statement(**options))
    assert parsed["bank"] == "auto"
    assert sorted(amounts(parsed)) == sorted(AMOUNTS)
    assert parsed["rows"][0]["bookedAt"] == "2026-04-01"
    assert parsed["summary"]["balanceChecked"] >= 4
    assert "SWIGGY" in parsed["rows"][0]["payee"]


def test_header_wrapped_over_two_lines_and_repeated_on_each_page():
    top = [(40, 700, "Txn"), (40, 690, "Date"), (110, 700, "Particulars"), (330, 700, "Withdrawal"), (330, 690, "Amount"),
           (420, 700, "Deposit"), (420, 690, "Amount"), (510, 700, "Balance")]  # fmt: skip
    pages = []
    for rows in (ROWS[:2], ROWS[2:]):
        items = list(top)
        for n, r in enumerate(rows[::-1]):
            items += [(right(x, t) if i > 1 else x, 660 - 16 * n, t) for i, (x, t) in enumerate(zip(X.values(), r)) if t]
        pages.append([*items, (40, 40, "Page 1 of 2")])
    parsed = read(make_pdf(pages[::-1]))
    assert sorted(amounts(parsed)) == sorted(AMOUNTS) and not parsed["issues"]


def test_dates_with_dots_and_impossible_dates():
    rows = [(r[0].replace("/", "."), *r[1:]) for r in ROWS]
    assert sorted(amounts(read(statement(rows)))) == sorted(AMOUNTS)
    parsed = read(statement([*ROWS[:4], ("32.04.2026", *ROWS[4][1:])]))
    assert len(parsed["rows"]) == 4


def test_scb_small_amount_before_a_small_balance():
    def line(day, text):
        return f"{day} Jan 2026{day} Jan 2026{text}"

    text = "\n".join(
        [
            "Standard Chartered", "Date Value Date DescriptionCheque DepositWithdrawalBalance",
            line("01", "BALANCE FORWARD10,000.50"),
            line("02", "UPI/1/TEA/PAY6001123450.509,950.00"),
            line("03", "UPI/2/BOOKS/PAY150.559,799.45"),
            line("04", "NOTICE ONLY9,799.45"),
        ]
    )  # fmt: skip
    parsed = parse_scb_statement(text)
    assert [(r["amount"], r["direction"], r["confidence"]) for r in parsed["rows"]] == [
        (50.5, "debit", "chain"),
        (150.55, "debit", "chain"),
    ]
    (left_out,) = parsed["issues"]
    assert (left_out["bookedAt"], left_out["position"]) == ("2026-01-04", 2)
    assert "NOTICE ONLY" in left_out["rawText"]


# ---- endpoints ----

PDF, EXCEL = "/imports/statement/pdf", "/imports/statement/excel"


def test_match_columns_by_hand(user):
    account = user.account()
    data = statement(titles=[""] * 5, rows=[(*r[:4], "") for r in ROWS])
    asked = user.upload(PDF, upload("s.pdf", data), accountId=account, dryRun="true")
    assert asked["summary"]["confidence"] == "low" and asked["table"]["columns"] == {}
    assert asked["table"]["sample"][0][0] == "01/04/2026"
    columns = json.dumps({"date": 0, "payee": 1, "withdrawal": 2, "deposit": 3})
    saved = user.upload(PDF, upload("s.pdf", data), accountId=account, columns=columns)
    assert saved["inserted"] == 5
    assert sorted(t["amount"] for t in user.get("/transactions")) == sorted(a for a, _ in AMOUNTS)
    dated = b"When,What,How much\nsoon,Tea,5\n01.04.2026 at 9,Tea,5\n01/04/2026,Tea,x\n"
    assert user.upload(EXCEL, upload("s.csv", dated), 422, accountId=account, dryRun="true")["code"] == "COLUMNS_NEEDED"
    for bad in ({"date": 0}, {"date": 0, "amount": 0}, {"date": 0, "amount": "1"}, {"date": 0, "x": 1}, [1]):
        user.upload(PDF, upload("s.pdf", data), 400, accountId=account, columns=json.dumps(bad))


def test_unknown_titles_are_reported_so_a_match_can_be_remembered(user):
    account = user.account()
    odd = ["Din", "Vivaran", "Udhaar", "Jama", ""]
    data = statement(titles=odd, rows=[(*r[:4], "") for r in ROWS])
    table = user.upload(PDF, upload("s.pdf", data), accountId=account, dryRun="true")["table"]
    assert table["titles"] == odd[:4] and table["columns"] == {}
    columns = json.dumps({"date": 0, "payee": 1, "withdrawal": 2, "deposit": 3})
    assert user.upload(PDF, upload("s.pdf", data), accountId=account, columns=columns)["inserted"] == 5
    sheet = b"Din,Vivaran,Rakam\n01/04/2026,Tea,5\n02/04/2026,Tea,6\n"
    asked = user.upload(EXCEL, upload("s.csv", sheet), 422, accountId=account, dryRun="true")
    assert asked["table"]["titles"] == ["Din", "Vivaran", "Rakam"]


def test_locked_pdf(user):
    account = user.account()
    data = statement(password="asha0101")
    for password, code in ((None, "PDF_PASSWORD_REQUIRED"), ("nope", "PDF_PASSWORD_INCORRECT")):
        form = {"password": password} if password else {}
        assert user.upload(PDF, upload("s.pdf", data), 422, accountId=account, **form)["code"] == code
    assert user.upload(PDF, upload("s.pdf", data), accountId=account, password="asha0101")["inserted"] == 5


def test_locked_workbook(user):
    book, plain, locked = openpyxl.Workbook(), io.BytesIO(), io.BytesIO()
    for row in (USUAL, *ROWS):
        book.active.append(list(row))
    book.save(plain)
    OOXMLFile(plain).encrypt("asha0101", locked)
    account = user.account()
    for password, code in ((None, "FILE_PASSWORD_REQUIRED"), ("nope", "FILE_PASSWORD_INCORRECT")):
        form = {"password": password} if password else {}
        got = user.upload(EXCEL, upload("s.xlsx", locked.getvalue()), 422, accountId=account, **form)
        assert got["code"] == code
    done = user.upload(EXCEL, upload("s.xlsx", locked.getvalue()), accountId=account, password="asha0101")
    assert done["inserted"] == 5


SHEET = b"""Date,Description,Debit,Credit,Balance
01/04/26,Opening Balance,,,1000.00
02/04/26,Good,100.00,,900.00
03/04/26,Misprint,50.00,,800.00
04/04/26,No amount,,,800.00
05/04/26,Last,10.00,,790.00
"""


def test_rows_needing_attention_are_listed_and_corrected(user):
    account = user.account()
    seen = user.upload(EXCEL, upload("s.csv", SHEET), accountId=account, dryRun="true")
    flagged, left_out = seen["attention"]
    assert (flagged["id"], flagged["amount"], flagged["included"], flagged["prevBalance"]) == ("r1", 50, True, 900)
    assert (left_out["id"], left_out["bookedAt"], left_out["included"]) == ("u0", "2026-04-04", False)
    assert "No amount" in left_out["rawText"]

    fixes = [
        {"id": "r1", "include": True, "bookedAt": "2026-04-03", "amount": 100, "direction": "debit", "payee": "Shop"},
        {"id": "u0", "include": True, "bookedAt": "2026-04-04", "amount": 5, "direction": "credit", "payee": "Refund"},
        {"id": "r2", "include": False},
    ]
    saved = user.upload(EXCEL, upload("s.csv", SHEET), accountId=account, corrections=json.dumps(fixes))
    assert saved["inserted"] == 3
    got = [(t["payee"], t["amount"], t["direction"]) for t in user.get("/transactions")]
    assert got == [("Refund", 5, "credit"), ("Shop", 100, "debit"), ("Good", 100, "debit")]

    # The re-check must not undo what the user typed.
    user.post("/imports/reparse", {"dryRun": False})
    assert Transaction.objects.filter(payee="Shop", amount=100).count() == 1


def test_untouched_attention_rows(user):
    saved = user.upload(EXCEL, upload("s.csv", SHEET), accountId=user.account())
    assert saved["inserted"] == 3


def test_bad_corrections(user):
    account = user.account()
    ok = {"id": "r0", "include": True, "bookedAt": "2026-04-03", "amount": 1, "direction": "debit"}
    for bad in ([{**ok, "id": "r99"}], [ok, ok], [{**ok, "amount": -1}], [{"id": "u0", "include": True}], "x"):
        user.upload(EXCEL, upload("s.csv", SHEET), 400, accountId=account, corrections=json.dumps(bad))
    user.upload(EXCEL, upload("s.csv", SHEET), 400, accountId=account, corrections="{")
    assert user.get("/transactions") == []

"""Synthetic statement text in each bank's public column layout, spaced or glued like PDF extraction."""

import re

MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()
OPENING = 123456.78

# UPI, NEFT salary, ATM, card, ACH, crore-sized amounts, same-day look-alikes.
ITEMS = [
    ("2023-04-01", "UPI-SWIGGY-SWIGGY@ICICI-ICIC0000001-309012345678-ORDER FOOD", 450, "debit", "0000309012345678"),
    ("2023-04-03", "NEFT CR-ICIC0000104-AMDOCS DEVELOPMENT CENTRE INDIA-YASH KULKARNI-ICICN23093012345", 185000, "credit", "ICICN23093012345"),
    ("2023-04-05", "ATM-NFS CASH WITHDRAWAL 416021XXXXXX1234", 10000, "debit", "309515012345"),
    ("2023-04-05", "UPI-ZOMATO-ZOMATO@HDFCBANK-HDFC0000001-309512345678-DINNER", 1299.5, "debit", "0000309512345678"),
    ("2023-04-05", "UPI-ZOMATO-ZOMATO@HDFCBANK-HDFC0000001-309512345678-DINNER", 1299.5, "debit", "0000309512345679"),
    ("2023-04-10", "ACH D- GROWW PAY SERVICES-123456789", 25000, "debit", "123456789"),
    ("2023-04-12", "POS 416021XXXXXX1234 RELIANCE RETAIL LTD", 9066.88, "debit", "309612345678"),
    ("2023-04-18", "IMPS-309812345678-RAHUL SHARMA-HDFC-XXXXXXXX5678-RENT SHARE", 12345.67, "credit", "309812345678"),
    ("2023-04-25", "RTGS CR-SBIN0000001-PROPERTY SALE PROCEEDS-UTR310012345678", 1234567.89, "credit", "0000310012345678"),
    ("2023-04-28", "INT.PD:01-01-2023 TO 31-03-2023", 612.4, "credit", ""),
]  # fmt: skip


def inr(n):
    whole, paise = f"{abs(n):.2f}".split(".")
    head, tail = whole[:-3], whole[-3:]
    if head:
        tail = re.sub(r"\B(?=(\d{2})+$)", ",", head) + "," + tail
    return f"{'-' if n < 0 else ''}{tail}.{paise}"


def dmy(day, sep="/", short=False):
    y, m, d = day.split("-")
    return sep.join((d, m, y[2:] if short else y))


def d_mon_y(day):
    y, m, d = day.split("-")
    return f"{int(d)} {MONTHS[int(m) - 1]} {y}"


def with_balances(opening, items):
    balance, out = opening, []
    for item in items:
        balance = round(balance + (item[2] if item[3] == "credit" else -item[2]), 2)
        out.append((*item, balance))
    return out


def _join(cells, glued):
    return ("" if glued else " ").join(c for c in cells if c)


def _cut(text):
    middle = len(text) // 2
    dash = text.rfind("-", 0, middle + 1)
    at = dash + 1 if dash > 5 else middle
    return text[:at], text[at:]


def _paged(rows, every, header):
    out = []
    for i, lines in enumerate(rows):
        if every and i and i % every == 0:
            out += ["Page 1 of 3", *header]
        out += lines
    return out


def hdfc(opening, items, glued=False, wrap=None, page_every=0):
    rows, header = [], ["Date Narration Chq./Ref.No. Value Dt Withdrawal Amt. Deposit Amt. Closing Balance"]
    items = with_balances(opening, items)
    for day, text, amount, direction, ref, balance in items:
        date = dmy(day, short=True)
        gap = "" if glued else " "
        amounts = _join([inr(amount), inr(balance)], glued)
        first, second = _cut(text)
        if wrap == "tail":
            rows.append([f"{date}{gap}{first}", _join([second, ref, date, amounts], glued)])
        elif wrap == "head":
            rows.append([f"{date}{gap}{_join([first, ref, date, amounts], glued)}", second])
        else:
            rows.append([f"{date}{gap}{_join([text, ref, date, amounts], glued)}"])
    summary = [
        "STATEMENT SUMMARY :-",
        "Opening Balance Dr Count Cr Count Debits Credits Closing Bal",
        f"{inr(opening)} 5 5 1 1 {inr(items[-1][-1])}",
    ]
    top = ["HDFC BANK LIMITED", "YASH KULKARNI", "Account Branch : PUNE KOTHRUD"]
    period = ["Statement From : 01/04/2023 To : 30/04/2023"]
    end = ["", *summary, "Generated On: 02-MAY-2023", "Closing balance includes funds earmarked for hold"]
    page_top = ["HDFC BANK LIMITED", "Account Branch : PUNE KOTHRUD", "Page No .: 2", *header]
    return "\n".join([*top, *period, *summary, *header, *_paged(rows, page_every, page_top), *end])


def icici(opening, items, glued=False, layout="B", opening_row=True, page_every=0):
    header = {
        "A": "Transaction date Value date Description Ref No./Cheque No. Debit Credit Balance",
        "B": "S No. Value Date Transaction Date Cheque Number Transaction Remarks "
        "Withdrawal Amount (INR) Deposit Amount (INR) Balance (INR)",
    }[layout]
    rows = []
    for i, (day, text, amount, direction, ref, balance) in enumerate(with_balances(opening, items), 1):
        d, amt = dmy(day), inr(amount)
        if layout == "B":
            columns = [amt, "0.00"] if direction == "debit" else ["0.00", amt]
            cells = [str(i), d, d, ref[:6] or "-", text, *columns, inr(balance)]
        else:
            cells = [d, d, text, ref, amt, inr(balance)]
        rows.append([_join(cells, glued)])
    top = ["ICICI Bank Limited", "Detailed Statement", "Statement of Transactions in Savings Account Number: 000401234567", header]
    if opening_row:
        top.append(f"{dmy(items[0][0])} B/F {inr(opening)}")
    end = ["Legends Used in Account Statement", "Total: 1.00 1.00"]
    return "\n".join([*top, *_paged(rows, page_every, ["Page 2 of 3", header]), *end])


def sbi(opening, items, glued=False, text_date=True):
    def date(day):
        return d_mon_y(day) if text_date else dmy(day, "-")

    rows = [
        _join([date(day), date(day), f"{'TO' if way == 'debit' else 'BY'} TRANSFER-{text}", ref, inr(amount), inr(balance)], glued)
        for day, text, amount, way, ref, balance in with_balances(opening, items)
    ]
    top = [
        "State Bank of India",
        "Account Statement from 1 Apr 2023 to 30 Apr 2023",
        "IFSC Code : SBIN0001234",
        "Txn Date Value Date Description Ref No./Cheque No. Debit Credit Balance",
        f"{date(items[0][0])} Balance Brought Forward {inr(opening)}",
    ]
    return "\n".join([*top, *rows, "Please do not share your ATM/Debit card, PIN or OTP"])


def axis(opening, items, glued=False):
    rows = [
        _join([dmy(day, "-"), ref[:6], text, inr(amount), inr(balance), "6012"], glued)
        for day, text, amount, _, ref, balance in with_balances(opening, items)
    ]
    top = [
        "Axis Bank Ltd.",
        "Statement of Axis Account No :917010012345678 for the period (From : 01-04-2023 To : 30-04-2023)",
        "IFSC Code : UTIB0000123",
        "Tran Date Chq No Particulars Debit Credit Balance Init. Br",
        f"{dmy(items[0][0], '-')} OPENING BALANCE {inr(opening)}",
    ]
    return "\n".join([*top, *rows, "CLOSING BALANCE", "Unless the constituent notifies the bank immediately"])


def kotak(opening, items, glued=False):
    rows = [
        _join([dmy(day, "-"), text, ref, f"{inr(amount)}({'Dr' if way == 'debit' else 'Cr'})", f"{inr(balance)}(Cr)"], glued)
        for day, text, amount, way, ref, balance in with_balances(opening, items)
    ]
    top = [
        "Kotak Mahindra Bank",
        "Account Statement",
        "IFSC: KKBK0001234",
        "Date Narration Chq/Ref No. Withdrawal (Dr)/ Deposit (Cr) Balance",
        f"{dmy(items[0][0], '-')} Opening balance {inr(opening)}(Cr)",
    ]
    return "\n".join([*top, *rows, "Statement Summary", "Kotak Mahindra Bank Limited"])


SCB = """
Standard Chartered
SCBL0036001
Date Value Date DescriptionCheque DepositWithdrawalBalance
01 Jun 202601 Jun 2026BALANCE FORWARD264,839.47
02 Jun 202602 Jun 2026UPI/123/CAFE100.00264,739.47
06 Jun 202606 Jun 2026011640904255798NACH DR IW:SCBL7010804252000659INDIAN BANK IDIB00290000026898SCBL003600120,550.00244,189.47
09 Jun 202609 Jun 2026NEFT SALARY112275.00356,464.47
"""

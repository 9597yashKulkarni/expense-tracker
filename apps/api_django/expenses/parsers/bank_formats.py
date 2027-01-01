"""Statement layouts per bank, and bank detection from branding text plus the table header."""

import re

from ..jsre import I, rx, split_lines
from .balance_chain import BankFormat


def _compact(s) -> str:
    return re.sub(r"[^a-z0-9]", "", str(s).lower())


def _hdfc_opening(text):
    """Opening balance from the summary box: first amount within three lines of its heading."""
    lines = split_lines(str(text))
    for i, line in enumerate(lines[:-1]):
        c = _compact(line)
        if "openingbalance" not in c or "closingbal" not in c:
            continue
        for following in lines[i + 1 : i + 4]:
            m = rx(r"(\d{1,3}(?:,\d{2,3})*,\d{3}\.\d{2}|\d+\.\d{2})").search(following)
            if m:
                return float(m[1].replace(",", ""))
    return None


BANK_FORMATS = [
    BankFormat(
        id="hdfc",
        label="HDFC Bank",
        brand=rx(r"hdfc\s*bank|HDFC0\d{6}", I),
        header_sets=[
            (["narration", "withdrawalamt", "closingbalance"], False),
            (["narration", "chqrefno", "depositamt"], False),
        ],
        header_tokens=[
            "date", "narration", "chqrefno", "chq", "refno", "valuedt", "withdrawalamt", "depositamt",
            "closingbalance",
        ],
        end_line=rx(
            r"^(?:statement\s*summary|generated\s*(?:on|by)|hdfc\s*bank\s*limited"
            r"|closing\s*balance\s*includes|state\s*account\s*branch)",
            I,
        ),
        summary_opening=_hdfc_opening,
    ),
    BankFormat(
        id="icici",
        label="ICICI Bank",
        serial=True,
        brand=rx(r"icici\s*bank|ICIC0\d{6}", I),
        header_sets=[
            (["transactionremarks", "withdrawalamount", "depositamount"], False),
            (["transactionremarks", "chequenumber", "balance"], False),
            (["transactiondate", "valuedate", "description", "debit", "credit", "balance"], True),
            (["transactiondate", "description", "refno", "debit", "credit", "balance"], True),
        ],
        header_tokens=[
            "sno", "valuedate", "transactiondate", "chequenumber", "transactionremarks",
            "withdrawalamountinr", "depositamountinr", "balanceinr", "description", "refnochequeno",
            "refno", "debit", "credit", "balance",
        ],
        end_line=rx(
            r"^(?:legends|total\s*:|page\s*total|closing\s*balance|statement\s*summary)", I
        ),
    ),
    BankFormat(
        id="sbi",
        label="State Bank of India",
        brand=rx(r"state\s*bank\s*of\s*india|SBIN0\d{6,}|\bSBI\b", I),
        header_sets=[
            (["txndate", "valuedate", "description", "debit", "credit", "balance"], False),
            (["txndate", "description", "refno", "debit", "credit"], False),
            (["details", "refno", "debit", "credit", "balance"], True),
        ],
        header_tokens=[
            "txndate", "valuedate", "description", "details", "refnochequeno", "refno", "chequeno",
            "debit", "credit", "balance",
        ],
        end_line=rx(
            r"^(?:please\s*do\s*not\s*share|this\s*is\s*a\s*computer|closing\s*balance"
            r"|statement\s*summary|\*\*\*)",
            I,
        ),
    ),
    BankFormat(
        id="axis",
        label="Axis Bank",
        brand=rx(r"axis\s*bank|UTIB0\d{6}", I),
        header_sets=[
            (["trandate", "chqno", "particulars", "debit", "credit", "balance"], False),
            (["particulars", "debit", "credit", "balance", "initbr"], False),
        ],
        header_tokens=[
            "trandate", "chqno", "particulars", "debit", "credit", "balance", "initbr", "initbr.", "sol",
        ],
        junk_tail=rx(r"(?<=\.\d{2})\s*\d{3,6}\s*$"),
        end_line=rx(
            r"^(?:opening\s*balance\s*:?\s*debit|closing\s*balance|transaction\s*total"
            r"|registered\s*office|unless\s*the\s*constituent|\*\*\*)",
            I,
        ),
    ),
    BankFormat(
        id="kotak",
        label="Kotak Mahindra Bank",
        brand=rx(r"kotak\s*mahindra|KKBK0\d{6}", I),
        header_sets=[
            (["narration", "chqrefno", "withdrawaldr", "depositcr"], False),
            (["narration", "withdrawal", "deposit", "balance"], True),
        ],
        header_tokens=[
            "date", "narration", "chqrefno", "chqrefno.", "withdrawaldr", "depositcr",
            "withdrawaldrdepositcr", "balance",
        ],
        end_line=rx(
            r"^(?:statement\s*summary|closing\s*balance|opening\s*balance\s*:|end\s*of\s*statement"
            r"|kotak\s*mahindra\s*bank\s*limited)",
            I,
        ),
    ),
]

# Any other bank: rows that start with a date and end in amount + balance. Trusted only when the
# running balance confirms the rows, so it needs no knowledge of the bank.
AUTO_FORMAT = BankFormat(
    id="auto",
    label="Other bank",
    brand=None,
    header_sets=[],
    header_tokens=[
        "date", "narration", "description", "particulars", "details", "remarks", "withdrawal",
        "deposit", "debit", "credit", "balance", "chq", "refno",
    ],
    end_line=rx(
        r"^(?:closing\s*balance|statement\s*summary|(?:grand\s*|page\s*)?total\b|end\s*of\s*statement"
        r"|legends|disclaimer)",
        I,
    ),
)

_BY_ID = {f.id: f for f in (*BANK_FORMATS, AUTO_FORMAT)}

SCB_BRAND = rx(r"SCBL\d{7}|standard chartered", I)
SCB_HEADER = rx(
    r"Description\s*Cheque|Deposit\s*Withdrawal\s*Balance|DepositWithdrawalBalance", I
)

BANK_LABELS = {
    "scb": "Standard Chartered",
    **{f.id: f.label for f in BANK_FORMATS},
    "auto": AUTO_FORMAT.label,
    "generic": "Unrecognised layout",
    "excel": "Spreadsheet",
    "email": "Bank alert email",
    "unknown": "Unknown",
}


def format_by_id(bank_id):
    return _BY_ID.get(bank_id)


def detect_banks(text) -> list:
    """Known banks scored by branding (+1) and table header (+2), best first."""
    body = str(text or "")
    c = _compact(body)
    out = []

    def add(bank, brand, header, layout=None):
        found = {
            "bank": bank,
            "label": BANK_LABELS[bank],
            "score": int(brand) + 2 * int(header),
            "brand": brand,
            "header": header,
        }
        if layout:
            found["layout"] = layout
        out.append(found)

    brand, header = bool(SCB_BRAND.search(body)), bool(SCB_HEADER.search(body))
    if brand or header:
        add("scb", brand, header)

    for f in BANK_FORMATS:
        brand = bool(f.brand.search(body))
        idx = next(
            (
                i
                for i, (tokens, needs_brand) in enumerate(f.header_sets)
                if (brand or not needs_brand) and all(t in c for t in tokens)
            ),
            None,
        )
        if brand or idx is not None:
            add(f.id, brand, idx is not None, None if idx is None else f"{f.id}-{idx + 1}")
    return sorted(out, key=lambda d: -d["score"])


def detect_bank(text):
    return next(iter(detect_banks(text)), None)

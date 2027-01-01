"""Consolidated Account Statement text -> holdings (closing balances only).

CAMS / KFintech statements are read by label. NSDL / CDSL statements are read from each ISIN and checked
arithmetically (units x price = value), because text order differs between statement versions.
"""

from dataclasses import dataclass, field

from ..jsre import I, rx, squash
from .common import (
    ParsedHolding,
    import_key_for,
    infer_holding_type,
    parse_date,
    parse_number,
    round_to,
)

_ISIN = rx(r"\bIN[A-Z0-9]{9}\d\b")
_DATE = r"\d{1,2}[-\s][A-Za-z]{3}[-\s]\d{4}"
_MONEY = r"(?:INR|Rs\.?|₹)?\s*(-?[\d,]+(?:\.\d+)?)"
_NUMBER = rx(r"^\(?-?[\d,]*\.?\d+\)?$")
_FOLIO = rx(r"Folio\s*No\.?\s*[:\-]?\s*(\d[\w]*(?:\s*\/\s*\w+)?)", I)
_AMC = rx(r"^([A-Za-z][A-Za-z0-9 &.'()-]{2,80}?(?:Mutual\s+Fund|\bMF\b))\s*$", I)


@dataclass
class CasResult:
    type: str
    holdings: list
    period_from: str | None
    period_to: str | None
    warnings: list


def detect_cas_type(text: str) -> str:
    def has(pattern):
        return rx(pattern, I).search(text)

    folio, isin = has(r"Folio\s*No"), _ISIN.search(text)
    if folio and has(r"Closing\s+Unit\s+Balance"):
        return "cams_kfintech"
    if isin and has(
        r"\bNSDL\b|\bCDSL\b|National\s+Securities\s+Depository|Central\s+Depository"
    ):
        return "nsdl_cdsl"
    if folio and has(r"ISIN"):
        return "cams_kfintech"
    if isin and has(r"Demat|Depository|Holding"):
        return "nsdl_cdsl"
    return "unknown"


def parse_cas_text(text) -> CasResult:
    body = str(text or "").replace("\r", "")
    kind = detect_cas_type(body)
    period_from, period_to = _period(body)
    lines = [line for line in (raw.strip() for raw in body.split("\n")) if line]
    if kind == "cams_kfintech":
        holdings, warnings = _parse_cams(lines, period_to)
    elif kind == "nsdl_cdsl":
        holdings, warnings = _parse_depository(lines, period_to)
    else:
        holdings = []
        warnings = ["Could not recognise this as a CAMS/KFintech or NSDL/CDSL statement"]
    return CasResult(kind, _merge_duplicates(holdings), period_from, period_to, warnings)


def _period(text):
    m = rx(rf"({_DATE})\s*(?:To|-|–)\s*({_DATE})", I).search(text)
    if m:
        return parse_date(m[1]), parse_date(m[2])
    m = rx(rf"(?:as\s+on|as\s+of)\s*:?\s*({_DATE})", I).search(text)
    return None, parse_date(m[1]) if m else None


def _merge_duplicates(rows):
    by_key = {}
    for row in rows:
        prev = by_key.setdefault(row.import_key, row)
        if prev is row:
            continue
        prev.quantity = round_to(prev.quantity + row.quantity, 6)
        if prev.cost_value is None:
            prev.cost_value = row.cost_value
        elif row.cost_value is not None:
            prev.cost_value = round_to(prev.cost_value + row.cost_value)
        if prev.market_value is not None and row.market_value is not None:
            prev.market_value = round_to(prev.market_value + row.market_value)
    return list(by_key.values())


# ---- CAMS / KFintech ----


@dataclass
class _Scheme:
    isin: str
    name: str
    folio: str | None
    amc: str | None
    lines: list = field(default_factory=list)


def _scheme_name(raw: str) -> str:
    s = squash(rx(r"\((?:Non-?\s*Demat|Demat)\)", I).sub(" ", raw))
    s = rx(r"[-–\s]+$").sub("", s).strip()
    # Leading RTA scheme code: "AXISBLUE-GR - Name" (spaced hyphen) or "P8087-Name" (has a digit).
    spaced = rx(r"^([A-Z0-9]{2,14}(?:-[A-Z0-9]{1,6})?)\s+-\s+([A-Za-z].*)$").search(s)
    if spaced:
        return spaced[2].strip()
    tight = rx(r"^([A-Za-z0-9]{2,14})-([A-Za-z].*)$").search(s)
    return tight[2].strip() if tight and rx(r"\d").search(tight[1]) else s


def _parse_cams(lines, period_to):
    warnings, holdings, schemes = [], [], []
    amc = folio = current = None
    prev_line = ""
    for line in lines:
        folio_match = _FOLIO.search(line)
        isin_match = rx(r"ISIN\s*:?\s*(IN[A-Z0-9]{9}\d)", I).search(line)
        if folio_match:
            current = None
            folio = rx(r"\s+").sub("", folio_match[1])
        elif not rx(r"[\d:]").search(line) and _AMC.search(line):
            current = None
            amc = squash(line)
        elif isin_match:
            before = line[: isin_match.start()]
            named = rx(r"[A-Za-z]{4}").search(rx(r"Advisor|Registrar", I).sub("", before))
            current = _Scheme(
                isin=isin_match[1].upper(),
                name=_scheme_name(before if named else prev_line),
                folio=folio,
                amc=amc,
                lines=[line[isin_match.start() :]],
            )
            schemes.append(current)
        elif current:
            current.lines.append(line)
        prev_line = line

    for scheme in schemes:
        holding = _cams_holding(scheme, period_to)
        if holding:
            holdings.append(holding)
        else:
            warnings.append(f"No closing unit balance found for {scheme.name or scheme.isin}")
    if not holdings:
        warnings.append("No mutual-fund schemes found in this statement")
    return holdings, warnings


def _cams_holding(scheme: _Scheme, period_to):
    block = " ".join(scheme.lines)
    closing = rx(r"Closing\s+Unit\s+Balance\s*:?\s*(-?[\d,]+(?:\.\d+)?)", I).search(block)
    if not closing:
        return None
    units = parse_number(closing[1])
    nav = rx(rf"NAV\s+on\s+({_DATE})\s*:?\s*{_MONEY}", I).search(block)
    cost = rx(rf"Total\s+Cost\s+Value\s*:?\s*{_MONEY}", I).search(block)
    market = rx(rf"Market\s+Value\s+on\s+({_DATE})\s*:?\s*{_MONEY}", I).search(block)
    price = parse_number(nav[2]) if nav else None
    market_value = parse_number(market[2]) if market else None
    if not (price and price > 0) and market_value is not None and units and units > 0:
        price = round_to(market_value / units, 4)
    cost_value = parse_number(cost[1]) if cost else None
    dated = nav or market
    return ParsedHolding(
        name=scheme.name,
        isin=scheme.isin,
        holding_type="mutual_fund",
        quantity=units,
        unit_price=price if price and price > 0 else None,
        price_as_of=(parse_date(dated[1]) if dated else None) or period_to,
        cost_value=cost_value if cost_value and cost_value > 0 else None,
        market_value=market_value,
        broker=scheme.amc,
        folio=scheme.folio,
        section="mf",
        import_key=import_key_for("mutual_fund", scheme.isin, scheme.name, scheme.folio),
    )


# ---- NSDL / CDSL ----


def _close(product, target) -> bool:
    return abs(product - target) <= max(1, abs(target) * 0.005)


def solve_holding_numbers(nums):
    """(quantity, price, value, cost or None) among a row's numbers, found by quantity x price = value."""
    for k in range(len(nums) - 1, 1, -1):
        for j in range(k - 1, 0, -1):
            for i in range(j):
                if min(nums[i], nums[j], nums[k]) > 0 and _close(nums[i] * nums[j], nums[k]):
                    return nums[i], nums[j], nums[k], _cost_among(nums, i, j)
    return None


def _cost_among(nums, i, j):
    """Total cost: a second (average price, total) pair before the price column."""
    for total in range(j - 1, 1, -1):
        for avg in range(total - 1, i, -1):
            if nums[avg] > 0 and nums[total] > 0 and _close(nums[i] * nums[avg], nums[total]):
                return nums[total]
    return None


def _tokens(s):
    return [t for t in (t.rstrip("#") for t in s.split()) if t]


def _split_name(tokens):
    """(name tokens, number tokens). Folio-like integers belong to the name."""
    end = next((i for i, t in enumerate(tokens) if _NUMBER.search(t) and "." in t), None)
    if end is None:
        end = next(
            (
                i
                for i, t in enumerate(tokens)
                if i > 0 and _NUMBER.search(t) and not rx(r"^\d{5,}$").search(t)
            ),
            len(tokens),
        )
    return tokens[:end], tokens[end:]


def _client_id(line):
    bo = rx(r"BO\s*ID\s*:?\s*(\d{12,16})", I).search(line)
    if bo:
        return bo[1]
    client = rx(r"Client\s*ID\s*:?\s*(\d{6,})", I).search(line)
    if not client:
        return None
    dp = rx(r"DP\s*ID\s*:?\s*(IN\d+|\d+)", I).search(line)
    return dp[1] + client[1] if dp and dp[1].startswith("IN") else client[1]


def _parse_depository(lines, period_to):
    warnings, holdings = [], []
    dp = client = None
    mf_section = False
    for n, line in enumerate(lines):
        dp_name = rx(
            r"DP\s*Name\s*:?\s*(.+?)(?=\s{2,}|\s+DP\s*ID|\s+Client|\s+BO\s*ID|$)", I
        ).search(line)
        if dp_name:
            dp, client = dp_name[1].strip(), None
        client = _client_id(line) or client
        match = _ISIN.search(line)
        if rx(r"^Mutual\s+Fund\s+Folios?\b", I).search(line):
            mf_section = True
        elif not match and rx(
            r"Demat\s+Account|Equities\s*\(E\)|Corporate\s+Bonds|Government\s+Securities|Holding\s+Statement",
            I,
        ).search(line):
            mf_section = False
        if not match:
            continue
        isin = match[0]
        if rx(r"^ISIN\b", I).search(line) and not rx(r"\d{2,}").search(line.replace(isin, "", 1)):
            continue

        name_tokens, number_tokens = _split_name(_tokens(line[match.end() :]))
        if sum(bool(_NUMBER.search(t)) for t in number_tokens) < 2 and n + 1 < len(lines):
            following = _tokens(lines[n + 1])
            if following and all(_NUMBER.search(t) or not t.strip("-") for t in following):
                number_tokens = number_tokens + following
        nums = [parse_number(t) for t in number_tokens if _NUMBER.search(t)]
        nums = [x for x in nums if x is not None]
        if len(nums) < 2:
            warnings.append(f"Could not read the numbers for {isin}")
            continue

        folio = None
        if isin.startswith("INF"):
            at = [i for i, t in enumerate(name_tokens) if rx(r"^\d{4,}(?:\/\d+)?$").search(t)]
            if at:
                folio = name_tokens.pop(at[-1])
        name = squash(rx(r"\b(?:NOT\s+AVAILABLE|N\/A)\b\s*$", I).sub("", " ".join(name_tokens)))

        solved = solve_holding_numbers(nums)
        if not solved:
            quantity, value = nums[0], nums[-1]
            price = round_to(value / quantity, 4) if quantity > 0 else None
            solved = quantity, price, value, None
            warnings.append(
                f"Quantity x price did not match value for {isin}; used first and last numbers"
            )
        quantity, price, value, cost = solved
        is_mf = isin.startswith("INF") and (folio is not None or mf_section)
        kind = "mutual_fund" if is_mf else infer_holding_type(isin, name)
        holdings.append(
            ParsedHolding(
                name=name or isin,
                isin=isin,
                holding_type=kind,
                quantity=quantity,
                unit_price=price,
                price_as_of=period_to,
                cost_value=cost,
                market_value=value,
                broker=None if is_mf else dp,
                folio=folio if is_mf else client,
                section="mf" if is_mf else "demat",
                import_key=import_key_for(kind, isin, name, folio if is_mf else None),
            )
        )
    if not holdings:
        warnings.append("No holdings found in this statement")
    return holdings, warnings

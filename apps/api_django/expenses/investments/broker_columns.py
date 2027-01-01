"""Column titles used by broker holdings exports, in order of preference."""

SYNONYMS = {
    "name": [
        "stock name", "company name", "security name", "scrip name", "instrument name", "name",
        "scrip", "stock", "security", "company", "instrument",
    ],
    "symbol": [
        "symbol", "stock symbol", "trading symbol", "ticker", "scrip symbol", "scrip code",
        "instrument",
    ],
    "isin": [
        "isin", "isin code", "isin no", "isin number",
    ],
    "qty": [
        "quantity available", "qty", "quantity", "net qty", "net quantity", "total quantity",
        "total qty", "holding qty", "holding quantity", "available quantity", "available qty",
        "balance qty", "free qty", "units",
    ],
    "avg": [
        "avg cost", "average price", "average buy price", "average cost price", "avg price",
        "avg buy price", "average cost", "buy avg", "buy average", "avg buy", "average price rs",
        "avg cost price", "purchase price",
    ],
    "price": [
        "ltp", "previous closing price", "closing price", "close price", "current market price",
        "market price", "cmp", "last price", "current price", "prev close", "market rate", "nav",
        "price", "unit price", "rate",
    ],
    "cost": [
        "invested", "buy value", "value at cost", "invested value", "total cost",
        "investment value", "cost value", "total investment", "purchase value", "cost",
    ],
    "value": [
        "cur val", "closing value", "value at market price", "current value", "market value",
        "present value", "value at market", "current val", "valuation",
    ],
}

"""Save parsed holdings: update known ones, adopt matching manual rows, never delete."""

from collections import Counter
from dataclasses import dataclass

from django.db import transaction
from django.db.models.functions import Now

from ..http import ApiError
from ..jscompat import opt_num
from ..models import FinancialAccount, Holding
from .common import ParsedHolding, normalize_name, round_to

ACCOUNT_TARGETS = {
    "cas_mf": ("mf", "Mutual funds (CAS)", "CAMS / KFintech"),
    "cas_demat": ("demat", "Demat (NSDL / CDSL CAS)", "NSDL / CDSL"),
}
_COUNT_NAMES = {"new": "inserted", "update": "updated", "unchanged": "unchanged", "skipped": "skipped"}


@dataclass
class Plan:
    row: ParsedHolding
    action: str  # new | update | unchanged | skipped
    existing: Holding | None = None
    reason: str | None = None
    price_usable: bool = True


def owned_investment_account(user_id, account_id) -> FinancialAccount:
    account = FinancialAccount.objects.filter(id=account_id, user_id=user_id).first()
    if not account:
        raise ApiError(400, "Invalid account", code="INVALID_ACCOUNT")
    if account.purpose != "investment":
        raise ApiError(
            400,
            "Choose an investment account (type Mutual fund or Demat) for holdings",
            code="INVALID_ACCOUNT",
        )
    return account


def describe_account(account, created=False, will_create=False) -> dict:
    return {
        "id": str(account.id) if not will_create else None,
        "name": account.name,
        "kind": account.kind,
        "created": created,
        "willCreate": will_create,
    }


def resolve_auto_account(user_id, target, broker_label=None, dry_run=False) -> dict:
    """The account an import goes to when none was chosen; created on demand unless it is a dry run."""
    if target == "broker":
        label = broker_label or "Broker"
        kind, name, institution = "demat", f"{label} (demat)", label
    else:
        kind, name, institution = ACCOUNT_TARGETS[target]
    needle = institution.lower().split("/")[0].strip()
    for a in FinancialAccount.objects.filter(
        user_id=user_id, purpose="investment", kind=kind
    ).order_by("created_at"):
        if target == "cas_mf" or needle in a.name.lower() or needle in (a.institution or "").lower():
            return describe_account(a)
    account = FinancialAccount(
        user_id=user_id, name=name, kind=kind, purpose="investment", institution=institution
    )
    if not dry_run:
        account.save(force_insert=True)
    return describe_account(account, created=not dry_run, will_create=dry_run)


def _same(a, b, places) -> bool:
    if a is None or b is None:
        return a is b
    return round_to(float(a), places) == round_to(float(b), places)


def _iso(day):
    return str(day)[:10] if day else None


def plan_holdings(existing, rows, as_of) -> list:
    """What an import would do for each row, given the account's current holdings."""
    by_key = {e.import_key: e for e in existing if e.import_key}
    manual = [e for e in existing if not e.import_key]
    return [_plan_row(row, by_key, manual, as_of) for row in rows]


def _adopt_manual(row, manual):
    """A hand-typed row for the same ISIN or name is taken over instead of duplicated."""
    name = normalize_name(row.name)
    for m in manual:
        same_isin = row.isin and row.isin in (m.isin, m.symbol_or_isin)
        if same_isin or (name and normalize_name(m.name) == name):
            manual.remove(m)
            return m
    return None


def _plan_row(row, by_key, manual, as_of) -> Plan:
    current = by_key.get(row.import_key) or _adopt_manual(row, manual)
    if not current:
        if row.quantity > 0:
            return Plan(row, "new")
        return Plan(row, "skipped", reason="zero balance")
    stored = _iso(current.as_of_date)
    if stored and as_of and stored > as_of and current.import_key:
        return Plan(row, "skipped", current, "newer data already stored")
    priced = _iso(current.price_as_of)
    price_usable = row.unit_price is not None and (
        not priced or not row.price_as_of or row.price_as_of >= priced
    )
    price = row.unit_price if price_usable else current.unit_price_inr
    cost = row.cost_value if row.cost_value is not None else current.cost_value_inr
    unchanged = (
        _same(current.quantity, row.quantity, 6)
        and _same(current.unit_price_inr, price, 4)
        and _same(current.cost_value_inr, cost, 2)
        and current.import_key == row.import_key
    )
    return Plan(row, "unchanged" if unchanged else "update", current, price_usable=price_usable)


def _preview(plan: Plan) -> dict:
    r = plan.row
    price = r.unit_price
    if plan.action == "update" and not plan.price_usable:
        price = opt_num(plan.existing.unit_price_inr)
    return {
        "name": r.name,
        "isin": r.isin,
        "holdingType": r.holding_type,
        "quantity": r.quantity,
        "unitPriceInr": price,
        "valueInr": round_to(price * r.quantity) if price is not None else r.market_value,
        "costValueInr": r.cost_value,
        "amcOrBroker": r.broker,
        "folioOrClientId": r.folio,
        "priceAsOf": r.price_as_of,
        "action": plan.action,
        "reason": plan.reason,
    }


def _summarize(plans) -> dict:
    actions = Counter(p.action for p in plans)
    counts = {"found": len(plans), **{name: actions[a] for a, name in _COUNT_NAMES.items()}}
    return {"counts": counts, "holdings": [_preview(p) for p in plans]}


def _load(user_id, account_id) -> list:
    if not account_id:
        return []
    return list(Holding.objects.filter(user_id=user_id, account_id=account_id))


def preview_import(user_id, account_id, rows, as_of) -> dict:
    return _summarize(plan_holdings(_load(user_id, account_id), rows, as_of))


@transaction.atomic
def apply_import(user_id, account_id, rows, as_of, source) -> dict:
    plans = plan_holdings(_load(user_id, account_id), rows, as_of)
    for plan in plans:
        if plan.action in ("new", "update"):
            _save(user_id, account_id, plan, as_of, source)
    return _summarize(plans)


def _save(user_id, account_id, plan: Plan, as_of, source):
    r = plan.row
    h = plan.existing or Holding(user_id=user_id, account_id=account_id)
    h.name = r.name
    h.symbol_or_isin = r.isin or r.symbol or h.symbol_or_isin
    h.quantity = r.quantity
    if r.unit_price is not None and plan.price_usable:
        h.unit_price_inr = r.unit_price
        h.price_source = "import"
        h.price_as_of = r.price_as_of or as_of
    h.as_of_date = as_of
    h.holding_type = r.holding_type
    h.isin = r.isin or h.isin
    h.cost_value_inr = r.cost_value if r.cost_value is not None else h.cost_value_inr
    h.amc_or_broker = r.broker or h.amc_or_broker
    h.folio_or_client_id = r.folio or h.folio_or_client_id
    h.source = source
    h.import_key = r.import_key
    h.updated_at = Now()
    h.save(force_insert=plan.existing is None)

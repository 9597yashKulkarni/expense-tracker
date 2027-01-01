import logging
from collections import Counter

from django.db.models import Q
from django.db.models.functions import Now
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..db import query
from ..fields import Choice, Day, Id, Num, Str, parse
from ..http import ApiError
from ..investments.amfi import AmfiUnavailable, load_nav_text, parse_nav_file
from ..investments.broker import BROKER_LABELS, parse_broker_workbook
from ..investments.cas import parse_cas_text
from ..investments.common import effective_holding_type, is_isin, ist_today, round_to
from ..investments.holdings_import import (
    apply_import,
    describe_account,
    owned_investment_account,
    preview_import,
    resolve_auto_account,
)
from ..jscompat import opt_num
from ..models import FinancialAccount, Holding
from ..parsers.pdf_text import extract_layout_text
from ..parsers.spreadsheet import read_sheets
from ..services.transactions import clean
from .base import form_flag, path_id, uploaded_file

log = logging.getLogger("expenses")

HOLDING_TYPES = ["mutual_fund", "stock", "etf", "bond", "other"]
MAX_FILE_MB = 25
MIN_TEXT_CHARS = 40


class HoldingInput(serializers.Serializer):
    accountId = Id()
    name = Str(min_length=1, max_length=200)
    symbolOrIsin = Str(max_length=32, required=False)
    quantity = Num(ge=0)
    unitPriceInr = Num(ge=0, required=False)
    asOfDate = Day(required=False)
    holdingType = Choice(HOLDING_TYPES, required=False)
    costValueInr = Num(ge=0, required=False)
    folioOrClientId = Str(max_length=60, required=False)
    amcOrBroker = Str(max_length=120, required=False)


class HoldingPatch(serializers.Serializer):
    name = Str(min_length=1, max_length=200, required=False)
    quantity = Num(ge=0, required=False)
    unitPriceInr = Num(ge=0, required=False, allow_null=True)
    costValueInr = Num(ge=0, required=False, allow_null=True)
    holdingType = Choice(HOLDING_TYPES, required=False, allow_null=True)
    asOfDate = Day(required=False)


class SnapshotInput(serializers.Serializer):
    accountId = Id()
    asOfDate = Day()
    balanceInr = Num()


class ImportForm(serializers.Serializer):
    accountId = Id(required=False)
    password = Str(max_length=200, required=False)
    brokerHint = Str(max_length=40, required=False)


def _wire(h: Holding) -> dict:
    quantity, price, cost = float(h.quantity), opt_num(h.unit_price_inr), opt_num(h.cost_value_inr)
    value = None if price is None else quantity * price
    gain = None if value is None or cost is None else value - cost
    return {
        "id": h.id,
        "accountId": h.account_id,
        "accountName": h.account.name,
        "name": h.name,
        "symbolOrIsin": h.symbol_or_isin,
        "quantity": quantity,
        "unitPriceInr": price,
        "valueInr": value,
        "asOfDate": h.as_of_date,
        "holdingType": effective_holding_type(vars(h)),
        "isin": h.isin or (h.symbol_or_isin if is_isin(h.symbol_or_isin) else None),
        "costValueInr": cost,
        "gainInr": gain,
        "gainPct": gain / cost * 100 if gain is not None and cost > 0 else None,
        "amcOrBroker": h.amc_or_broker,
        "folioOrClientId": h.folio_or_client_id,
        "priceSource": h.price_source,
        "priceAsOf": h.price_as_of,
        "source": h.source,
        "updatedAt": h.updated_at,
    }


def _assert_own_account(user_id, account_id):
    if not FinancialAccount.objects.filter(id=account_id, user_id=user_id).exists():
        raise ApiError(400, "Invalid account")


def _own(request, holding_id) -> Holding:
    holding = (
        Holding.objects.select_related("account")
        .filter(id=path_id(holding_id, "Holding not found"), user_id=request.user.id)
        .first()
    )
    if not holding:
        raise ApiError(404, "Holding not found")
    return holding


class Holdings(APIView):
    def get(self, request):
        rows = Holding.objects.filter(user_id=request.user.id).select_related("account")
        return Response([_wire(h) for h in rows.order_by("account__name", "name", "created_at", "id")])

    def post(self, request):
        d = parse(HoldingInput, request.data)
        _assert_own_account(request.user.id, d["accountId"])
        code = clean(d.get("symbolOrIsin"))
        price = d.get("unitPriceInr")
        created = Holding.objects.create(
            user_id=request.user.id,
            account_id=d["accountId"],
            name=d["name"].strip(),
            symbol_or_isin=code,
            isin=code.upper() if is_isin(code) else None,
            quantity=d["quantity"],
            unit_price_inr=price,
            as_of_date=d.get("asOfDate"),
            holding_type=d.get("holdingType"),
            cost_value_inr=d.get("costValueInr"),
            amc_or_broker=clean(d.get("amcOrBroker")),
            folio_or_client_id=clean(d.get("folioOrClientId")),
            price_source=None if price is None else "manual",
            price_as_of=None if price is None else d.get("asOfDate") or ist_today(),
        )
        return Response(_wire(_own(request, str(created.id))), status=201)


class HoldingDetail(APIView):
    def patch(self, request, id):
        d = parse(HoldingPatch, request.data)
        changes = {}
        if "name" in d:
            changes["name"] = d["name"].strip()
        if "unitPriceInr" in d:
            priced = d["unitPriceInr"] is not None
            changes["unit_price_inr"] = d["unitPriceInr"]
            changes["price_source"] = "manual" if priced else None
            changes["price_as_of"] = ist_today() if priced else None
        for field, column in (
            ("quantity", "quantity"),
            ("costValueInr", "cost_value_inr"),
            ("holdingType", "holding_type"),
            ("asOfDate", "as_of_date"),
        ):
            if field in d:
                changes[column] = d[field]
        holding = _own(request, id)
        if not changes:
            raise ApiError(400, "No fields to update")
        Holding.objects.filter(id=holding.id).update(**changes, updated_at=Now())
        return Response(_wire(_own(request, id)))

    def delete(self, request, id):
        _own(request, id).delete()
        return Response({"ok": True})


class HoldingSnapshots(APIView):
    def post(self, request):
        d = parse(SnapshotInput, request.data)
        _assert_own_account(request.user.id, d["accountId"])
        query(
            """INSERT INTO balance_snapshots (user_id, account_id, as_of_date, balance_inr)
               VALUES ($1, $2, $3, $4)
               ON CONFLICT (account_id, as_of_date) DO UPDATE SET balance_inr = EXCLUDED.balance_inr""",
            [request.user.id, d["accountId"], d["asOfDate"], d["balanceInr"]],
        )
        return Response({"ok": True})


class _ImportFile(APIView):
    file_label = ""

    def post(self, request):
        sent = {k: v for k, v in request.data.items() if k != "accountId" or v != ""}
        form = parse(ImportForm, sent, error="Invalid form fields")
        file = uploaded_file(request, MAX_FILE_MB)
        if not file:
            raise ApiError(400, f'Attach the {self.file_label} as "file"', code="FILE_REQUIRED")
        chosen = None
        if form.get("accountId"):
            chosen = owned_investment_account(request.user.id, form["accountId"])
        dry_run = form_flag(request, "dryRun")
        return Response({"dryRun": dry_run, **self.run(request.user.id, file.read(), form, chosen, dry_run)})

    def run(self, user_id, data, form, chosen, dry_run) -> dict:
        raise NotImplementedError


def _run_import(user_id, groups, chosen, dry_run, as_of, source, broker_label=None) -> dict:
    """Preview or save each group of holdings into its account (the chosen one, or by target)."""
    counts, accounts, holdings = Counter(), [], []
    for target, rows in groups.items():
        if chosen:
            account = describe_account(chosen)
        else:
            account = resolve_auto_account(user_id, target, broker_label, dry_run)
        if dry_run:
            out = preview_import(user_id, account["id"], rows, as_of)
        else:
            out = apply_import(user_id, account["id"], rows, as_of, source)
        counts.update(out["counts"])
        accounts.append(account)
        holdings += [{**h, "accountName": account["name"]} for h in out["holdings"]]
    return {
        "counts": dict(counts),
        "accounts": accounts,
        "holdings": holdings,
        "totalValueInr": round_to(sum(h["valueInr"] or 0 for h in holdings)),
    }


class ImportCas(_ImportFile):
    """CAMS/KFintech or NSDL/CDSL statement. The password is used once and never stored or logged."""

    file_label = "CAS PDF"

    def run(self, user_id, data, form, chosen, dry_run):
        try:
            text = extract_layout_text(data, form.get("password"))
        except ApiError:
            raise
        except Exception as e:  # damaged or unusual PDFs fail in many ways inside the reader
            log.warning("CAS PDF could not be read: %s", type(e).__name__)
            raise ApiError(422, "This file could not be read as a PDF", code="PDF_UNREADABLE")
        if len("".join(text.split())) < MIN_TEXT_CHARS:
            raise ApiError(
                422,
                "No text found in this PDF (scanned image?). Download the CAS PDF again from "
                "CAMS/KFintech/NSDL/CDSL.",
                code="PDF_NO_TEXT",
            )
        cas = parse_cas_text(text)
        if cas.type == "unknown":
            raise ApiError(
                422,
                "This does not look like a CAMS / KFintech or NSDL / CDSL consolidated account statement",
                code="CAS_NOT_RECOGNISED",
                warnings=cas.warnings,
            )
        if not cas.holdings:
            raise ApiError(
                422,
                "The statement was recognised but no holdings could be read from it",
                code="CAS_NO_HOLDINGS",
                casType=cas.type,
                warnings=cas.warnings,
            )
        priced = next((h.price_as_of for h in cas.holdings if h.price_as_of), None)
        as_of = cas.period_to or priced or ist_today()
        groups = {}
        for h in cas.holdings:
            target = "chosen" if chosen else "cas_mf" if h.section == "mf" else "cas_demat"
            groups.setdefault(target, []).append(h)
        return {
            "casType": cas.type,
            "periodFrom": cas.period_from,
            "periodTo": cas.period_to,
            "asOfDate": as_of,
            "warnings": cas.warnings,
            **_run_import(user_id, groups, chosen, dry_run, as_of, "cas"),
        }


class ImportBroker(_ImportFile):
    file_label = "holdings file"

    def run(self, user_id, data, form, chosen, dry_run):
        try:
            sheets, _ = read_sheets(data)
        except Exception:  # openpyxl and xlrd raise many types for damaged files
            raise ApiError(
                422, "This file could not be read as CSV or Excel", code="BROKER_FILE_UNREADABLE"
            )
        hint = form.get("brokerHint") if form.get("brokerHint") != "auto" else None
        if hint and hint not in BROKER_LABELS:
            raise ApiError(400, "Unknown broker", code="UNKNOWN_BROKER")
        parsed = parse_broker_workbook(sheets, ist_today(), hint)
        if not parsed:
            raise ApiError(
                422,
                "Could not find a holdings table (needs a name / symbol / ISIN column and a quantity "
                "column with a price or value column)",
                code="BROKER_FORMAT_UNKNOWN",
            )
        if not parsed["holdings"]:
            raise ApiError(
                422,
                "The file has a holdings header but no holdings rows",
                code="BROKER_NO_HOLDINGS",
                warnings=parsed["warnings"],
            )
        label = BROKER_LABELS[parsed["broker"]]
        groups = {"broker": parsed["holdings"]}
        return {
            "broker": parsed["broker"],
            "brokerLabel": label,
            "sheets": parsed["sheets"],
            "skippedRows": parsed["skipped"],
            "warnings": parsed["warnings"],
            **_run_import(user_id, groups, chosen, dry_run, ist_today(), "broker", label),
        }


class RefreshPrices(APIView):
    """Latest AMFI NAV for every mutual fund held. Stocks and ETFs have no price source."""

    def post(self, request):
        user_id = request.user.id
        try:
            text, from_cache = load_nav_text(form_flag(request, "force"))
            index = parse_nav_file(text)
            if not index.count:
                raise AmfiUnavailable("AMFI returned a file without any NAV rows")
        except AmfiUnavailable as e:
            query(
                """INSERT INTO price_refresh_log (user_id, source, status, message)
                   VALUES ($1, 'amfi', 'error', $2)""",
                [user_id, e.error],
            )
            raise
        held = Holding.objects.filter(
            Q(holding_type="mutual_fund")
            | Q(holding_type=None, isin__startswith="INF")
            | Q(holding_type=None, symbol_or_isin__startswith="INF"),
            user_id=user_id,
            quantity__gt=0,
        )
        updated = unchanged = 0
        not_found = []
        for h in held:
            code = h.isin or (h.symbol_or_isin or "").upper()
            code = code if h.isin or code.startswith("INF") else None
            entry = index.match(code, h.name)
            if not entry:
                not_found.append(h.name)
                continue
            if h.price_source != "manual" and h.price_as_of and str(h.price_as_of) > entry.date:
                unchanged += 1
                continue
            h.unit_price_inr, h.price_as_of, h.price_source = entry.nav, entry.date, "amfi"
            h.isin = h.isin or code
            h.updated_at = Now()
            h.save(update_fields=["unit_price_inr", "price_as_of", "price_source", "isin", "updated_at"])
            updated += 1
        query(
            """INSERT INTO price_refresh_log (user_id, source, status, nav_as_of, updated_count, not_found_count)
               VALUES ($1, 'amfi', 'ok', $2, $3, $4)""",
            [user_id, index.as_of, updated, len(not_found)],
        )
        return Response(
            {
                "updated": updated,
                "unchanged": unchanged,
                "notFound": not_found,
                "checked": updated + unchanged + len(not_found),
                "asOf": index.as_of,
                "source": "amfi",
                "fromCache": from_cache,
                "schemesInFile": index.count,
            }
        )


def _allocation(groups: dict, total: float) -> list:
    rows = [
        {
            **g,
            "valueInr": round_to(g["valueInr"]),
            "pct": round_to(g["valueInr"] / total * 100, 1) if total > 0 else 0,
        }
        for g in groups.values()
    ]
    return sorted(rows, key=lambda g: -g["valueInr"])


class InvestmentSummary(APIView):
    def get(self, request):
        holdings = list(Holding.objects.filter(user_id=request.user.id).select_related("account"))
        by_type, by_account = {}, {}
        value = cost = gain_value = gain_cost = 0.0
        with_cost = unpriced = 0
        for h in holdings:
            price, c = opt_num(h.unit_price_inr), opt_num(h.cost_value_inr)
            v = float(h.quantity) * (price or 0)
            value += v
            unpriced += price is None
            if c is not None:
                cost += c
                with_cost += 1
                if price is not None:
                    gain_value += v
                    gain_cost += c
            kind = effective_holding_type(vars(h))
            account = {"accountId": h.account_id, "name": h.account.name, "kind": h.account.kind}
            for groups, key, label in (
                (by_type, kind, {"type": kind}),
                (by_account, h.account_id, account),
            ):
                g = groups.setdefault(key, {**label, "valueInr": 0, "count": 0})
                g["valueInr"] += v
                g["count"] += 1
        priced_on = [h.price_as_of for h in holdings if h.price_as_of]
        last = query(
            """SELECT refreshed_at, nav_as_of, updated_count, not_found_count
               FROM price_refresh_log WHERE user_id = $1 AND status = 'ok'
               ORDER BY refreshed_at DESC LIMIT 1""",
            [request.user.id],
        ).first
        gain = gain_value - gain_cost
        return Response(
            {
                "holdingCount": len(holdings),
                "totalValueInr": round_to(value),
                "totalCostInr": round_to(cost),
                "holdingsWithCost": with_cost,
                "holdingsWithoutPrice": unpriced,
                "unrealisedGainInr": round_to(gain),
                "unrealisedGainPct": round_to(gain / gain_cost * 100) if gain_cost > 0 else None,
                "gainBasisCostInr": round_to(gain_cost),
                "allocationByType": _allocation(by_type, value),
                "allocationByAccount": _allocation(by_account, value),
                "latestPriceAsOf": max(priced_on, default=None),
                "oldestPriceAsOf": min(priced_on, default=None),
                "lastPriceRefresh": {
                    "refreshedAt": last["refreshed_at"],
                    "navAsOf": last["nav_as_of"],
                    "updated": last["updated_count"],
                    "notFound": last["not_found_count"],
                    "source": "amfi",
                }
                if last
                else None,
            }
        )

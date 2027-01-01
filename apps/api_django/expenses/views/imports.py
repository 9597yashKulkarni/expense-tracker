import json

from pdfminer.pdfparser import PDFSyntaxError
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from ..fields import Bool, Choice, Day, Id, Num, Str, is_uuid, parse, validation_detail
from ..http import ApiError
from ..models import FinancialAccount
from ..parsers.pdf_text import read_statement_pdf
from ..parsers.spreadsheet import parse_spreadsheet
from ..parsers.statement import parse_statement_pdf, table_preview
from ..services.import_batch import import_statement_batch
from ..services.import_review import apply_corrections, attention_rows
from ..services.reparse import run_reparse
from .base import DIRECTIONS, body, uploaded_file

MAX_FILE_MB = 12
PREVIEW_ROWS = 15


class RowInput(serializers.Serializer):
    bookedAt = Day()
    amount = Num(gt=0)
    direction = Choice(DIRECTIONS)
    payee = Str(max_length=200, required=False)
    note = Str(max_length=500, required=False)
    externalRef = Str(max_length=120, required=False)
    rawText = Str(max_length=4000, required=False)


class StatementInput(serializers.Serializer):
    accountId = Id()
    incremental = Bool(default=True)
    rows = RowInput(many=True, min_length=1, max_length=5000)


class Correction(serializers.Serializer):
    id = Str(max_length=12)
    include = Bool()
    bookedAt = Day(required=False)
    amount = Num(gt=0, required=False)
    direction = Choice(DIRECTIONS, required=False)
    payee = Str(max_length=200, required=False)


class Corrections(serializers.Serializer):
    items = Correction(many=True, max_length=5000)


COLUMN_ROLES = {"date", "payee", "withdrawal", "deposit", "amount", "direction", "balance"}


def _json_field(form, name):
    try:
        return json.loads(form.get(name) or "null")
    except ValueError:
        raise ApiError(400, f"{name} is not valid JSON")


def _corrections(form) -> list:
    items = _json_field(form, "corrections") or []
    found = parse(Corrections, {"items": items}, error="Invalid corrections")["items"]
    for c in found:
        if c["include"] and not all(c.get(k) for k in ("bookedAt", "amount", "direction")):
            raise ApiError(400, "Every included row needs a date, a type and an amount")
    return found


def _columns(form):
    """{role: column index} matched by the user, or None."""
    columns = _json_field(form, "columns")
    if not columns:
        return None
    valid = (
        isinstance(columns, dict)
        and columns.keys() <= COLUMN_ROLES
        and all(type(i) is int and 0 <= i < 40 for i in columns.values())
        and len(set(columns.values())) == len(columns)
    )
    if not valid:
        raise ApiError(400, "Match each column only once")
    if "date" not in columns or not columns.keys() & {"withdrawal", "deposit", "amount"}:
        raise ApiError(400, "Choose the date column and at least one amount column")
    return columns


class ReparseInput(serializers.Serializer):
    accountId = Id(required=False)
    # "from" is a Python keyword, so the two dates are declared in get_fields.
    dryRun = Bool(default=True)
    includePayee = Bool(default=True)

    def get_fields(self):
        return {**super().get_fields(), "from": Day(required=False), "to": Day(required=False)}


class ImportRows(APIView):
    """Rows already read by the client."""

    def post(self, request):
        d = parse(StatementInput, request.data, error="Invalid import payload")
        return Response(
            import_statement_batch(
                request.user.id, d["accountId"], d["rows"], incremental=d["incremental"]
            )
        )


class ImportFile(APIView):
    """Bank statement upload; dryRun=true shows what was read without saving it."""

    label = ""

    def read(self, data: bytes, password, columns) -> dict:
        raise NotImplementedError

    def post(self, request):
        file = uploaded_file(request, MAX_FILE_MB)
        if not file or not file.size:
            raise ApiError(400, "File required")
        form = body(request)
        account_id = form.get("accountId")
        if not is_uuid(account_id):
            raise ApiError(400, "accountId required")
        columns = _columns(form)
        corrections = _corrections(form)
        try:
            # The password is used once and never stored or logged.
            parsed = self.read(file.read(), form.get("password") or None, columns)
        except ApiError:
            raise
        except Exception as e:  # any damaged file ends up here, whichever reader noticed it
            raise ApiError(422, f"Could not parse {self.label}: {str(e) or type(e).__name__}")

        rows, issues = parsed["rows"], parsed.get("issues", [])
        meta = {
            "bank": parsed["bank"],
            "bankLabel": parsed["summary"]["bankLabel"],
            "summary": parsed["summary"],
        }
        if "textPreview" in parsed:
            meta["textPreview"] = parsed["textPreview"]
        dry_run = form.get("dryRun") == "true"
        if dry_run and parsed["bank"] in ("auto", "excel", "generic", "unknown", "legacy"):
            cells = parsed.get("cells") or (parsed["table"].cells if parsed.get("table") else [])
            meta["table"] = table_preview(cells)
        if not rows and not (issues and corrections):
            if meta.get("table"):
                message = "The columns could not be recognised. Match them below to read this file."
                raise ApiError(422, message, code="COLUMNS_NEEDED", **meta)
            raise ApiError(422, f"No rows found in {self.label}", **meta)
        if dry_run:
            return Response(
                {
                    "dryRun": True,
                    "parsed": len(rows),
                    "rows": rows[:PREVIEW_ROWS],
                    "attention": attention_rows(rows, issues),
                    **meta,
                }
            )
        rows = apply_corrections(rows, issues, corrections)
        if not rows:
            raise ApiError(400, "Every row is left out, so there is nothing to save")
        result = import_statement_batch(
            request.user.id,
            account_id,
            rows,
            incremental=form.get("incremental") != "false",
            replace=form.get("replace") == "true",
        )
        return Response({**result, **meta, "fileName": file.name})


class ImportExcel(ImportFile):
    label = "Excel"

    def read(self, data, password, columns):
        return parse_spreadsheet(data, password, columns)


class ImportPdf(ImportFile):
    label = "PDF"

    def read(self, data, password, columns):
        try:
            pdf = read_statement_pdf(data, password)
        except PDFSyntaxError:
            raise ValueError("Invalid PDF structure")
        if not pdf.text.strip():
            raise ApiError(
                422,
                "This PDF has no readable text; it looks like a scan. Download the statement from your bank instead.",
                code="PDF_NO_TEXT",
            )
        return {**parse_statement_pdf(pdf, columns), "textPreview": pdf.text[:500]}


class Reparse(APIView):
    """Read rows imported earlier again with today's parsers. Only previews unless dryRun is false."""

    def post(self, request):
        s = ReparseInput(data=body(request))
        if not s.is_valid():
            raise ApiError(400, "Invalid re-check request", details=validation_detail(s))
        d = s.validated_data
        first_day, last_day = d.get("from"), d.get("to")
        if first_day and last_day and first_day > last_day:
            raise ApiError(400, '"from" must not be after "to"')
        account_id = d.get("accountId")
        if account_id and not FinancialAccount.objects.filter(
            id=account_id, user_id=request.user.id
        ).exists():
            raise ApiError(400, "Invalid account")
        return Response(
            run_reparse(
                request.user.id,
                account_id=account_id,
                first_day=first_day,
                last_day=last_day,
                dry_run=d["dryRun"],
                include_payee=d["includePayee"],
            )
        )

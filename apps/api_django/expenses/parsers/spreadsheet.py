"""Excel, CSV and HTML-table bank exports -> sheets of cells -> statement rows."""

import csv
import io
from html.parser import HTMLParser

import msoffcrypto
import openpyxl
import xlrd

from ..http import ApiError
from ..jsre import I, rx
from .balance_chain import PARSER_VERSION
from .bank_formats import BANK_FORMATS
from .row_utils import read_table
from .summary import build_parse_summary, table_stats


def _xlsx(data):
    book = openpyxl.load_workbook(io.BytesIO(data), data_only=True)
    for sheet in book.worksheets:
        yield sheet.title, [["" if c is None else c for c in row] for row in sheet.iter_rows(values_only=True)]


def _xls(data):
    book = xlrd.open_workbook(file_contents=data)

    def value(cell):
        if cell.ctype == xlrd.XL_CELL_DATE:
            return xlrd.xldate_as_datetime(cell.value, book.datemode)
        if cell.ctype == xlrd.XL_CELL_BOOLEAN:
            return bool(cell.value)
        return "" if cell.ctype == xlrd.XL_CELL_ERROR else cell.value

    for sheet in book.sheets():
        yield sheet.name, [[value(c) for c in sheet.row(r)] for r in range(sheet.nrows)]


class _TableReader(HTMLParser):
    """Many banks' ".xls" downloads are really an HTML table."""

    def __init__(self):
        super().__init__()
        self.rows = []
        self.cell = None

    def _end_cell(self):
        if self.cell is not None and self.rows:
            self.rows[-1].append(" ".join("".join(self.cell).split()))
        self.cell = None

    def handle_starttag(self, tag, attrs):
        if tag in ("tr", "td", "th"):
            self._end_cell()
        if tag == "tr":
            self.rows.append([])
        elif tag in ("td", "th"):
            self.cell = []
        elif tag == "br" and self.cell is not None:
            self.cell.append(" ")

    def handle_endtag(self, tag):
        if tag in ("tr", "td", "th", "table"):
            self._end_cell()

    def handle_data(self, data):
        if self.cell is not None:
            self.cell.append(data)


def _text(data):
    """Cells stay text, so "01/04/2023" is never reinterpreted as a US month/day date."""
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        text = data.decode("utf-16")
    else:
        try:
            text = data.decode("utf-8-sig")
        except UnicodeDecodeError:
            text = data.decode("cp1252", errors="replace")
    if rx(r"<(?:html|table)\b", I).search(text[:4096]):
        reader = _TableReader()
        reader.feed(text)
        yield "Sheet1", reader.rows
        return
    delimiter = max(",\t;|", key=text[:4096].count)
    yield "Sheet1", list(csv.reader(io.StringIO(text, newline=""), delimiter=delimiter))


def read_sheets(data: bytes):
    """([(sheet name, rows of cells)], 'xlsx' | 'csv')."""
    if data[:2] == b"PK":
        return list(_xlsx(data)), "xlsx"
    if data[:4] == b"\xd0\xcf\x11\xe0":
        return list(_xls(data)), "xlsx"
    return list(_text(data)), "csv"


def _unlock(data: bytes, password=None) -> bytes:
    """Decrypted copy of a password-protected .xlsx/.xls; other files are returned as they are."""
    if data[:4] != b"\xd0\xcf\x11\xe0":
        return data
    try:
        book = msoffcrypto.OfficeFile(io.BytesIO(data))
        locked = book.is_encrypted()
    except Exception:  # an old or unusual .xls: let the reader decide
        return data
    if not locked:
        return data
    if not password:
        raise ApiError(
            422,
            "This file is password protected - enter the password",
            code="FILE_PASSWORD_REQUIRED",
        )
    out = io.BytesIO()
    try:
        book.load_key(password=password)
        book.decrypt(out)
    except Exception:
        raise ApiError(
            422,
            "The password is wrong for this file - check it and try again",
            code="FILE_PASSWORD_INCORRECT",
        )
    return out.getvalue()


def detect_bank_from_title(text):
    """Bank named in the title rows above the table."""
    if rx(r"standard chartered|SCBL\d{7}", I).search(text):
        return "scb"
    return next((f.id for f in BANK_FORMATS if f.brand.search(text)), None)


def parse_spreadsheet(data: bytes, password=None, columns=None) -> dict:
    sheets, fmt = read_sheets(_unlock(data, password))
    rows, unread, bank = [], [], "unknown"
    used = next((cells for _, cells in sheets if cells), [])
    for _, cells in sheets:
        rows, unread = read_table(cells, columns)
        if rows:
            used = cells
            title = "\n".join(" ".join(map(str, r)) for r in cells[:30])
            bank = detect_bank_from_title(title) or "excel"
            break
    summary = build_parse_summary(
        rows,
        bank,
        fmt=fmt,
        detection={"brand": bank != "excel", "header": True, "layout": "spreadsheet columns"},
        stats=table_stats(rows, unread),
        closing=rows[-1].get("balance") if rows else None,
    )
    tagged = [{**r, "bank": "excel", "parserVersion": PARSER_VERSION} for r in rows]
    return {"rows": tagged, "issues": unread, "bank": bank, "summary": summary, "cells": used}

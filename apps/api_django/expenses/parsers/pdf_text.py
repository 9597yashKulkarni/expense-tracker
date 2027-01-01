"""PDF -> text, reproducing how the Node API read PDFs so that the statement parsers see the same input.

`extract_statement_text` follows pdf-parse (pdf.js 1.10): text runs in drawing order, columns on one
line glued together unless a small gap separates them, a newline whenever the baseline changes.
`extract_layout_text` rebuilds visual lines and puts two spaces between columns (used for CAS files).
"""

import io
import math
from contextlib import contextmanager
from dataclasses import dataclass, field

from pdfminer.pdfdevice import PDFDevice
from pdfminer.pdfdocument import PDFPasswordIncorrect
from pdfminer.pdffont import PDFUnicodeNotDefined
from pdfminer.pdfinterp import PDFPageInterpreter, PDFResourceManager
from pdfminer.pdfpage import PDFPage
from pdfminer.utils import mult_matrix, translate_matrix

from ..http import ApiError
from ..jscompat import js_round
from ..jsre import rx
from .pdf_table import page_lines

# pdf.js thresholds, as multiples of the font's space width.
SPACE, MULTI_SPACE, MULTI_SPACE_MAX = 0.3, 1.5, 4

LIGATURES = {"ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl", "ﬅ": "st", "ﬆ": "st"}


@dataclass
class Item:
    x: float
    y: float
    height: float
    scale: float
    space: float
    may_break: bool
    text: list = field(default_factory=list)
    width: float = 0.0
    last_advance: float = 0.0

    def add_gap(self, width: float):
        if not self.space or width < self.space * SPACE:
            return
        count = 1 if width < self.space * MULTI_SPACE else js_round(width / self.space)
        self.text.append(" " * count)


def _space_width(font) -> float:
    """Width of a space in text units; pdf.js falls back to other narrow glyphs, then the default."""
    cached = getattr(font, "_space_width", None)
    if cached is not None:
        return cached
    cids = {}
    unicode_map = getattr(font, "unicode_map", None)
    for cid, ch in getattr(unicode_map, "cid2unichr", {}).items():
        cids.setdefault(ch, cid)
    width = 0.0
    for ch in " -1i":
        cid = cids.get(ch, None if font.is_multibyte() else ord(ch))
        width = font.char_width(cid) if cid is not None else 0
        if width:
            break
    font._space_width = width or font.default_width * 0.001
    return font._space_width


class _ItemDevice(PDFDevice):
    def __init__(self, rsrcmgr):
        super().__init__(rsrcmgr)
        self.items = []
        self.current = None

    def begin_page(self, page, ctm):
        self.items, self.current = [], None

    def end_page(self, page):
        self.flush()

    def flush(self):
        if self.current:
            self.items.append(self.current)
        self.current = None

    def continue_line(self, advance: float) -> bool:
        """A small move to the right on the same line extends the current run."""
        cur = self.current
        if not cur or not 0 < advance <= cur.space * MULTI_SPACE_MAX:
            return False
        gap = advance - cur.last_advance
        cur.width += gap
        cur.add_gap(gap)
        return True

    def _ensure(self, ts) -> Item:
        if not self.current:
            matrix = mult_matrix(ts.matrix, self.ctm)
            x, y = ts.linematrix
            a, b, c, d, e, f = translate_matrix(matrix, (x, y + ts.rise))
            self.current = Item(
                x=e,
                y=round(f, 6),
                height=math.hypot(c, d) * ts.fontsize,
                scale=math.hypot(a, b),
                space=_space_width(ts.font) * ts.fontsize,
                may_break=not (getattr(ts.font, "flags", 0) or 0) & 1,
            )
        return self.current

    def render_string(self, textstate, seq, ncs, graphicstate):
        ts = textstate
        font = ts.font
        if font is None:
            return
        scaling = ts.scaling * 0.01
        x, y = ts.linematrix
        for obj in seq:
            ts.linematrix = (x, y)
            item = self._ensure(ts)
            if isinstance(obj, (int, float)):
                advance = -obj * ts.fontsize / 1000
                x += advance * scaling
                if item.may_break and item.space and advance > item.space * MULTI_SPACE_MAX:
                    self.flush()
                    continue
                item.width += advance * scaling
                if advance > 0:
                    item.add_gap(advance)
            elif isinstance(obj, (bytes, bytearray)):
                run = 0.0
                for cid in font.decode(obj):
                    spacing = ts.charspace
                    if cid == 32 and not font.is_multibyte():
                        spacing += ts.wordspace
                        if ts.wordspace > 0:
                            item.add_gap(ts.wordspace)
                    try:
                        ch = font.to_unichr(cid)
                    except PDFUnicodeNotDefined:
                        ch = ""
                    item.text.append(LIGATURES.get(ch, ch))
                    run += (font.char_width(cid) * ts.fontsize + spacing) * scaling
                x += run
                item.last_advance = run
                item.width += run
        ts.linematrix = (x, y)


class _ItemInterpreter(PDFPageInterpreter):
    """Ends the current run at the same operators as pdf.js.

    pdfminer reads each operator's declared argument count, so the signatures must stay explicit.
    """

    def do_BT(self):
        self.device.flush()
        super().do_BT()

    def do_Ts(self, rise):
        self.device.flush()
        super().do_Ts(rise)

    def do_Tz(self, scale):
        self.device.flush()
        super().do_Tz(scale)

    def do_TL(self, leading):
        self.device.flush()
        super().do_TL(leading)

    def do_TD(self, tx, ty):
        self.device.flush()
        super().do_TD(tx, ty)

    def do_T_a(self):
        self.device.flush()
        super().do_T_a()

    def do_gs(self, name):
        self.device.flush()
        super().do_gs(name)

    def do_Do(self, xobjid_arg):
        self.device.flush()
        super().do_Do(xobjid_arg)

    def do_Tf(self, fontid, fontsize):
        before = (self.textstate.font, self.textstate.fontsize)
        pending = self.device.current
        super().do_Tf(fontid, fontsize)
        if pending and before != (self.textstate.font, self.textstate.fontsize):
            self.device.flush()

    def do_Td(self, tx, ty):
        if not (ty == 0 and self.device.continue_line(tx)):
            self.device.flush()
        super().do_Td(tx, ty)

    def do_Tm(self, a, b, c, d, e, f):
        old = self.textstate.matrix
        det = a * d - b * c
        same_line = (a, b, c, d) == tuple(old[:4]) and f == old[5] and det
        if not (same_line and self.device.continue_line((e - old[4]) * d / det)):
            self.device.flush()
        super().do_Tm(a, b, c, d, e, f)


def _pages(data: bytes, password: str = ""):
    rsrcmgr = PDFResourceManager()
    device = _ItemDevice(rsrcmgr)
    interpreter = _ItemInterpreter(rsrcmgr, device)
    for page in PDFPage.get_pages(io.BytesIO(data), password=password, check_extractable=False):
        interpreter.process_page(page)
        yield device.items


@contextmanager
def _password_errors(password):
    try:
        yield
    except PDFPasswordIncorrect:
        if password:
            raise ApiError(
                422,
                "The password is wrong for this PDF - check it and try again",
                code="PDF_PASSWORD_INCORRECT",
            )
        raise ApiError(
            422,
            "This PDF is password protected - enter the password",
            code="PDF_PASSWORD_REQUIRED",
        )


def _page_text(items) -> str:
    text = ""
    last_y = None
    for item in items:
        text += "".join(item.text) if not last_y or last_y == item.y else "\n" + "".join(item.text)
        last_y = item.y
    return f"\n\n{text}"


def extract_statement_text(data: bytes) -> str:
    return "".join(map(_page_text, _pages(data)))


@dataclass
class StatementPdf:
    text: str  # as the bank parsers expect it, columns possibly glued
    layout: str  # visual lines with gaps between columns
    lines: list  # positioned boxes


def read_statement_pdf(data: bytes, password=None) -> StatementPdf:
    text, layout, lines = "", [], []
    with _password_errors(password):
        for number, items in enumerate(_pages(data, password or "")):
            text += _page_text(items)
            layout.extend(_visual_lines(items))
            lines.extend(page_lines(items, number))
    return StatementPdf(text, "\n".join(layout), lines)


def _visual_lines(items) -> list:
    boxes = [i for i in items if "".join(i.text).strip()]
    boxes.sort(key=lambda i: (-i.y, i.x))
    lines = []
    for box in boxes:
        tolerance = max(2, (box.height or 8) * 0.45)
        if lines and abs(lines[-1][0] - box.y) <= tolerance:
            lines[-1][1].append(box)
        else:
            lines.append((box.y, [box]))
    out = []
    for _, line in lines:
        text, end = "", None
        for box in sorted(line, key=lambda i: i.x):
            s = "".join(box.text)
            width = box.width * box.scale
            if end is not None:
                gap = box.x - end
                char = width / len(s) if width else 4
                if gap > char * 2.2:
                    text = text.rstrip() + "  "
                elif gap > char * 0.25 and not text[-1:].isspace():
                    text += " "
            text += s
            end = box.x + width
        out.append(rx(r"[ \t]+$").sub("", text))
    return out


def extract_layout_text(data: bytes, password=None) -> str:
    with _password_errors(password):
        return "\n".join("\n".join(_visual_lines(items)) for items in _pages(data, password or ""))

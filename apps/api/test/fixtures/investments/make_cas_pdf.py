"""Regenerate cas_protected.pdf (synthetic CAMS-style page, password ABCDE1234F01011990).

Needs `pypdf` (RC4-128 encryption works without extra packages):
    python3 make_cas_pdf.py
"""
import io
from pypdf import PdfReader, PdfWriter

LINES = [
    (72, 760, "Consolidated Account Statement"),
    (72, 744, "01-Apr-2023 To 31-Mar-2024"),
    (72, 720, "Axis Mutual Fund"),
    (72, 704, "Folio No: 91012345678 / 12"),
    (72, 688, "AXISBLUE-GR - Axis Bluechip Fund - Regular Growth - ISIN: INF846K01131(Advisor: ARN-12345) Registrar : CAMS"),
    (72, 672, "Closing Unit Balance: 1,706.478"),
    (300, 672, "NAV on 31-Mar-2024: INR 73.5100"),
    (72, 656, "Total Cost Value: 1,00,000.00"),
    (300, 656, "Market Value on 31-Mar-2024: INR 1,25,446.64"),
]


def build_plain():
    content = "BT /F1 9 Tf\n"
    for x, y, text in LINES:
        safe = text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
        content += f"1 0 0 1 {x} {y} Tm ({safe}) Tj\n"
    content += "ET"
    objs = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 842 842] /Contents 4 0 R "
        "/Resources << /Font << /F1 5 0 R >> >> >>",
        f"<< /Length {len(content)} >>\nstream\n{content}\nendstream",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    out = "%PDF-1.4\n"
    offsets = []
    for i, body in enumerate(objs, 1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n{body}\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n"
    for off in offsets:
        out += f"{off:010d} 00000 n \n"
    out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n"
    return out.encode("latin-1")


plain = build_plain()
open("cas_plain.pdf", "wb").write(plain)
writer = PdfWriter()
for page in PdfReader(io.BytesIO(plain)).pages:
    writer.add_page(page)
writer.encrypt("ABCDE1234F01011990", algorithm="RC4-128")
with open("cas_protected.pdf", "wb") as fh:
    writer.write(fh)

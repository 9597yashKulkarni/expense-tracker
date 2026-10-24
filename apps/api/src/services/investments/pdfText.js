/**
 * Password-aware PDF text extraction for CAS statements.
 *
 * The installed `pdf-parse` (1.1.x, bundled pdf.js 1.10) cannot pass a password to pdf.js, so CAS
 * files (normally protected with PAN / DOB) cannot be opened with it. We use `pdfjs-dist`'s
 * `password` option instead and rebuild lines from the text items' coordinates, putting two or more
 * spaces between table columns so the parsers can split cells reliably.
 */

export class PdfPasswordError extends Error {
  constructor(code, message) {
    super(message);
    this.name = 'PdfPasswordError';
    this.code = code;
    this.status = 422;
  }
}

let pdfjsPromise;
function loadPdfjs() {
  pdfjsPromise ??= import('pdfjs-dist/legacy/build/pdf.mjs');
  return pdfjsPromise;
}

/**
 * Group text items into lines (by y) and cells (by x gaps).
 * @param {{str: string, x: number, y: number, width: number, height: number}[]} items
 */
export function itemsToLines(items) {
  const filtered = items.filter((it) => it.str && it.str.trim() !== '');
  filtered.sort((a, b) => b.y - a.y || a.x - b.x);
  const lines = [];
  for (const it of filtered) {
    const tol = Math.max(2, (it.height || 8) * 0.45);
    const last = lines[lines.length - 1];
    if (last && Math.abs(last.y - it.y) <= tol) {
      last.items.push(it);
    } else {
      lines.push({ y: it.y, items: [it] });
    }
  }
  return lines.map((line) => {
    line.items.sort((a, b) => a.x - b.x);
    let out = '';
    let prevEnd = null;
    for (const it of line.items) {
      if (prevEnd != null) {
        const gap = it.x - prevEnd;
        const charW = it.width && it.str.length ? it.width / it.str.length : 4;
        if (gap > charW * 2.2) out += '  ';
        else if (gap > charW * 0.25 || !/\S$/.test(out)) out += ' ';
      }
      out += it.str.trim() === '' ? ' ' : it.str;
      prevEnd = it.x + (it.width || 0);
    }
    return out.replace(/[ \t]+$/g, '');
  });
}

/**
 * @param {Buffer|Uint8Array} buffer
 * @param {{password?: string}} [opts]
 * @returns {Promise<{text: string, pages: number}>}
 * @throws {PdfPasswordError} code PDF_PASSWORD_REQUIRED | PDF_PASSWORD_INCORRECT
 */
export async function extractPdfText(buffer, { password } = {}) {
  const pdfjs = await loadPdfjs();
  const data = new Uint8Array(buffer.buffer ? Buffer.from(buffer) : buffer);
  const task = pdfjs.getDocument({
    data,
    password: password || undefined,
    useSystemFonts: true,
    isEvalSupported: false,
    verbosity: 0,
  });
  let doc;
  try {
    doc = await task.promise;
  } catch (err) {
    if (err?.name === 'PasswordException') {
      if (err.code === pdfjs.PasswordResponses.NEED_PASSWORD) {
        throw new PdfPasswordError(
          'PDF_PASSWORD_REQUIRED',
          'This PDF is password protected - enter the password',
        );
      }
      throw new PdfPasswordError(
        'PDF_PASSWORD_INCORRECT',
        'The password is wrong for this PDF - check it and try again',
      );
    }
    throw err;
  }
  try {
    const pageTexts = [];
    for (let p = 1; p <= doc.numPages; p += 1) {
      const page = await doc.getPage(p);
      const content = await page.getTextContent();
      const items = content.items
        .filter((it) => typeof it.str === 'string')
        .map((it) => ({
          str: it.str,
          x: it.transform[4],
          y: it.transform[5],
          width: it.width,
          height: it.height,
        }));
      pageTexts.push(itemsToLines(items).join('\n'));
      page.cleanup();
    }
    return { text: pageTexts.join('\n'), pages: doc.numPages };
  } finally {
    await doc.destroy();
  }
}

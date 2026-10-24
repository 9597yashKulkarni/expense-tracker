import XLSX from 'xlsx';
import { rowsFromTable } from './rowUtils.js';
import { BANK_FORMATS } from './bankFormats.js';
import { PARSER_VERSION } from './balanceChain.js';

function isBinaryWorkbook(buffer) {
  const b = buffer.subarray(0, 4);
  const zip = b[0] === 0x50 && b[1] === 0x4b;
  const ole = b[0] === 0xd0 && b[1] === 0xcf && b[2] === 0x11 && b[3] === 0xe0;
  return zip || ole;
}

/** Bank name from the title rows above the table ("HDFC BANK Ltd.", "Account Statement - Axis Bank" ...). */
export function detectBankFromSheetText(text) {
  const t = String(text || '');
  if (/standard chartered|SCBL\d{7}/i.test(t)) return 'scb';
  for (const f of BANK_FORMATS) if (f.brand.test(t)) return f.id;
  return null;
}

/**
 * Parse an Excel / CSV bank export. CSV text is read as raw strings so "01/04/2023" is never
 * reinterpreted as a US month/day date by the spreadsheet reader.
 */
export function parseExcelBufferDetailed(buffer) {
  const binary = isBinaryWorkbook(buffer);
  const wb = XLSX.read(buffer, { type: 'buffer', cellDates: binary, raw: !binary });
  for (const sheetName of wb.SheetNames) {
    const sheet = wb.Sheets[sheetName];
    const asArrays = XLSX.utils.sheet_to_json(sheet, { header: 1, defval: '', raw: true });
    let rows = rowsFromTable(asArrays);
    if (!rows.length) rows = rowsFromTable(XLSX.utils.sheet_to_json(sheet, { defval: '' }));
    if (!rows.length) continue;
    const title = asArrays
      .slice(0, 30)
      .map((r) => (Array.isArray(r) ? r.join(' ') : ''))
      .join('\n');
    const bank = detectBankFromSheetText(title) ?? 'excel';
    const tagged = rows.map((r) => ({ ...r, bank: 'excel', parserVersion: PARSER_VERSION }));
    return { rows: tagged, bank, format: binary ? 'xlsx' : 'csv' };
  }
  return { rows: [], bank: 'unknown', format: binary ? 'xlsx' : 'csv' };
}

export function parseExcelBuffer(buffer) {
  return parseExcelBufferDetailed(buffer).rows;
}

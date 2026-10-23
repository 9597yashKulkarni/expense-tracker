import pdf from 'pdf-parse';
import { normalizeDate, parseAmount, directionFromText } from './rowUtils.js';

const BANK_PARSERS = [parseHdfcText, parseIciciText, parseGenericTableText];

export async function parsePdfBuffer(buffer) {
  const data = await pdf(buffer);
  const text = data.text || '';
  for (const parser of BANK_PARSERS) {
    const rows = parser(text);
    if (rows.length >= 3) return { rows, bank: parser.name, textPreview: text.slice(0, 500) };
  }
  const fallback = parseGenericTableText(text);
  return {
    rows: fallback,
    bank: fallback.length ? 'generic' : 'unknown',
    textPreview: text.slice(0, 500),
  };
}

function parseHdfcText(text) {
  const rows = [];
  const lines = text.split(/\r?\n/);
  for (const line of lines) {
    if (!/hdfc|upi|neft|imps/i.test(line) && !/\d{1,2}\/\d{1,2}\/\d{2,4}/.test(line)) continue;
    const row = parseBankLine(line);
    if (row) rows.push(row);
  }
  return dedupeRows(rows);
}

function parseIciciText(text) {
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    if (!/icici|upi|debited|credited/i.test(line)) continue;
    const row = parseBankLine(line);
    if (row) rows.push(row);
  }
  return dedupeRows(rows);
}

function parseGenericTableText(text) {
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (trimmed.length < 10) continue;
    const row = parseBankLine(trimmed);
    if (row) rows.push(row);
  }
  return dedupeRows(rows);
}

function parseBankLine(line) {
  const dateMatch = line.match(/(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}-\d{2}-\d{2})/);
  const amountMatch =
    line.match(/([\d,]+\.\d{2})\s*(CR|DR)?/i) ||
    line.match(/(?:Rs\.?|INR|₹)\s*([\d,]+(?:\.\d{2})?)/i);
  if (!dateMatch || !amountMatch) return null;
  const bookedAt = normalizeDate(dateMatch[1]);
  const amount = parseAmount(amountMatch[1]);
  if (!bookedAt || !amount) return null;
  const direction = directionFromText(`${line} ${amountMatch[2] || ''}`, amountMatch[0]);
  const payee = line
    .replace(dateMatch[0], '')
    .replace(amountMatch[0], '')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 200);
  return {
    bookedAt,
    amount,
    direction,
    payee: payee || undefined,
    rawText: line.slice(0, 500),
  };
}

function dedupeRows(rows) {
  const seen = new Set();
  return rows.filter((r) => {
    const k = `${r.bookedAt}|${r.amount}|${r.direction}|${r.payee || ''}`;
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
}

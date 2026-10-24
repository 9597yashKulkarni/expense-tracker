import pdf from 'pdf-parse';
import { normalizeDate, parseAmount, directionFromText } from './rowUtils.js';
import { parseScbStatement } from './scbParser.js';
import { parseChainText, PARSER_VERSION } from './balanceChain.js';
import { detectBanks, formatById } from './bankFormats.js';
import { buildParseSummary } from './summary.js';

/** Line-heuristic parsers, only used when no header-driven parser accepts the text. */
const LEGACY_PARSERS = [
  { bank: 'hdfc', parse: parseHdfcText },
  { bank: 'icici', parse: parseIciciText },
  { bank: 'sbi', parse: parseSbiText },
  { bank: 'axis', parse: parseAxisText },
  { bank: 'generic', parse: parseGenericTableText },
];

function tagLegacy(rows) {
  return rows.map((r) => ({ ...r, bank: 'legacy', parserVersion: PARSER_VERSION, confidence: 'heuristic' }));
}

/**
 * Header/column-driven parse for the detected bank(s). A bank is accepted when its table header was
 * found (any number of rows) or, with branding only, when at least 3 rows validate against the balance chain.
 */
function parseDetected(body) {
  for (const d of detectBanks(body)) {
    let result;
    if (d.bank === 'scb') {
      result = parseScbStatement(body);
    } else {
      const cfg = formatById(d.bank);
      if (!cfg) continue;
      result = parseChainText(body, cfg);
    }
    const accepted = d.header ? result.rows.length >= 1 : (result.stats?.chain ?? 0) >= 3;
    if (accepted) return { ...result, detection: d };
  }
  return null;
}

/** Sync parse for tests and reuse after text extraction. */
export function parsePdfText(text) {
  const body = text || '';

  const detected = parseDetected(body);
  if (detected) {
    const bank = detected.detection.bank;
    return {
      rows: detected.rows,
      bank,
      detection: detected.detection,
      summary: buildParseSummary({ ...detected, bank, format: 'pdf' }),
    };
  }

  for (const { bank, parse } of LEGACY_PARSERS) {
    const rows = parse(body);
    if (rows.length >= 3) {
      const tagged = tagLegacy(rows);
      return { rows: tagged, bank, summary: buildParseSummary({ rows: tagged, bank: 'legacy', format: 'pdf' }) };
    }
  }
  const fallback = tagLegacy(parseGenericTableText(body));
  const bank = fallback.length ? 'generic' : 'unknown';
  return {
    rows: fallback,
    bank,
    summary: buildParseSummary({ rows: fallback, bank: fallback.length ? 'generic' : 'unknown', format: 'pdf' }),
  };
}

export async function parsePdfBuffer(buffer) {
  const data = await pdf(buffer);
  const text = data.text || '';
  const { rows, bank, summary, detection } = parsePdfText(text);
  return { rows, bank, summary, detection, textPreview: text.slice(0, 500) };
}

function parseHdfcText(text) {
  if (!/hdfc/i.test(text)) return [];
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
  if (!/icici/i.test(text)) return [];
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    if (!/icici|upi|debited|credited/i.test(line)) continue;
    const row = parseBankLine(line);
    if (row) rows.push(row);
  }
  return dedupeRows(rows);
}

function parseSbiText(text) {
  const headerHint = /state bank|\bsbi\b|yono|sbiin/i.test(text);
  if (!headerHint) return [];
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    if (!/sbi|yono|neft|imps|upi|withdrawal|deposit|\d{2}-\d{2}-\d{4}/i.test(line)) continue;
    const row = parseSbiLine(line) || parseBankLine(line);
    if (row) rows.push(row);
  }
  return dedupeRows(rows);
}

function parseAxisText(text) {
  const headerHint = /axis bank|\baxis\b/i.test(text);
  if (!headerHint) return [];
  const rows = [];
  for (const line of text.split(/\r?\n/)) {
    if (!/axis|upi|neft|imps|debited|credited|\d{1,2}\/\d{1,2}\/\d{2,4}/i.test(line)) continue;
    const row = parseBankLine(line);
    if (row) rows.push(row);
  }
  return dedupeRows(rows);
}

/** SBI statements often use DD-MM-YYYY then narration then amount with Dr/Cr suffix. */
function parseSbiLine(line) {
  const dateMatch = line.match(/(\d{2}-\d{2}-\d{4}|\d{2}\/\d{2}\/\d{4})/);
  const amountMatch = line.match(/([\d,]+\.\d{2})\s*(Dr|Cr|DR|CR)\b/i);
  if (!dateMatch || !amountMatch) return null;
  const bookedAt = normalizeDate(dateMatch[1]);
  const amount = parseAmount(amountMatch[1]);
  if (!bookedAt || !amount) return null;
  const suffix = amountMatch[2].toLowerCase();
  const direction = suffix.startsWith('c') ? 'credit' : 'debit';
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
  const dateMatch =
    line.match(/(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}-\d{2}-\d{2})/) ||
    line.match(/(\d{1,2} [A-Za-z]{3} \d{4})/);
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

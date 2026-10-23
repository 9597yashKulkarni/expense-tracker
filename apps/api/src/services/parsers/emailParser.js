import { normalizeDate, parseAmount, directionFromText } from './rowUtils.js';

/**
 * Parse Indian bank / UPI alert emails into transaction rows.
 * @returns {Array<{ bookedAt: string, amount: number, direction: string, payee?: string, rawText: string }>}
 */
export function parseEmailAlerts({ subject = '', text = '', html = '' }) {
  const body = [subject, text, stripHtml(html)].filter(Boolean).join('\n');
  const rows = [];

  // One consolidated alert per email (most common)
  const single = parseSingleAlert(body);
  if (single) rows.push(single);

  // Some digests list multiple lines
  if (rows.length <= 1) {
    const lines = body.split(/\r?\n/);
    for (const line of lines) {
      if (line.length < 12) continue;
      const row = parseLine(line);
      if (row && !rows.some((r) => r.rawText === row.rawText)) rows.push(row);
    }
  }

  return rows.slice(0, 20);
}

function parseSingleAlert(body) {
  const amountMatch =
    body.match(/(?:Rs\.?|INR|₹)\s*([\d,]+(?:\.\d{1,2})?)/i) ||
    body.match(/(?:debited|credited|spent|paid)\s*(?:with|for|by)?\s*(?:Rs\.?|INR|₹)?\s*([\d,]+(?:\.\d{1,2})?)/i);
  if (!amountMatch) return null;

  const amount = parseAmount(amountMatch[1]);
  if (!amount) return null;

  const direction = directionFromText(body, amountMatch[0]);
  const dateMatch =
    body.match(/(\d{1,2}[/-]\d{1,2}[/-]\d{2,4})/) ||
    body.match(/(\d{4}-\d{2}-\d{2})/);
  const bookedAt = dateMatch ? normalizeDate(dateMatch[1]) : todayIso();
  if (!bookedAt) return null;

  let payee;
  const vpa = body.match(/VPA[:\s]+([^\s,]+)/i) || body.match(/UPI[/-]([A-Za-z0-9._-]+)/i);
  if (vpa) payee = vpa[1];
  const merchant = body.match(/(?:at|to|from)\s+([A-Z0-9][A-Za-z0-9 .&'-]{2,40})/);
  if (!payee && merchant) payee = merchant[1].trim();

  return {
    bookedAt,
    amount,
    direction,
    payee,
    rawText: body.slice(0, 4000),
  };
}

function parseLine(line) {
  const amountMatch = line.match(/(?:Rs\.?|INR|₹)?\s*([\d,]+(?:\.\d{1,2})?)/);
  if (!amountMatch) return null;
  const amount = parseAmount(amountMatch[1]);
  if (!amount || amount > 50_000_000) return null;
  const dateMatch = line.match(/(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}-\d{2}-\d{2})/);
  const bookedAt = dateMatch ? normalizeDate(dateMatch[1]) : todayIso();
  if (!bookedAt) return null;
  return {
    bookedAt,
    amount,
    direction: directionFromText(line, amountMatch[0]),
    payee: line.replace(amountMatch[0], '').trim().slice(0, 200) || undefined,
    rawText: line.slice(0, 500),
  };
}

function stripHtml(html) {
  return String(html || '')
    .replace(/<[^>]+>/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function todayIso() {
  return new Date().toISOString().slice(0, 10);
}

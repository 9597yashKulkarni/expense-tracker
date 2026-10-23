import { normalizeDate, parseAmount, directionFromText } from './rowUtils.js';

const ROW_START = /^\d{1,2} [A-Za-z]{3} \d{4}\d{1,2} [A-Za-z]{3} \d{4}/;

/**
 * Standard Chartered (SCBL) savings statements: duplicated "01 Jun 2026" dates,
 * multi-line UPI narration, txn amount + running balance concatenated at row end.
 */
export function parseScbText(text) {
  if (!/SCBL\d{7}|standard chartered/i.test(text)) return [];

  const chunks = collapseScbStatement(text);
  /** @type {import('./rowUtils.js').ImportRow[]} */
  const rows = [];
  let prevBalance = null;

  for (const chunk of chunks) {
    const header = chunk.match(/^(\d{1,2} [A-Za-z]{3} \d{4})(\d{1,2} [A-Za-z]{3} \d{4})/);
    if (!header) continue;

    const bookedAt = normalizeDate(header[1]);
    if (!bookedAt) continue;
    const body = chunk.slice(header[0].length);

    if (/BALANCE FORWARD/i.test(body)) {
      const bal = parseAmount(body.match(/([\d,]+\.\d{2})$/)?.[1]);
      if (bal != null) prevBalance = bal;
      continue;
    }

    const tail = body.match(/([\d,]+\.\d{2})([\d,]+\.\d{2})$/);
    if (!tail) continue;

    const amount = parseAmount(tail[1]);
    const balance = parseAmount(tail[2]);
    if (!amount || balance == null) continue;

    const description = body.slice(0, body.length - tail[0].length).replace(/\s+/g, ' ').trim();
    let direction;
    if (prevBalance != null) {
      direction = balance > prevBalance ? 'credit' : 'debit';
      if (balance === prevBalance) direction = directionFromText(description, '');
    } else {
      direction = directionFromText(description, '');
    }
    prevBalance = balance;

    const payee = shortenPayee(description);
    rows.push({
      bookedAt,
      amount,
      direction,
      payee,
      rawText: chunk.slice(0, 500),
    });
  }

  return rows;
}

function collapseScbStatement(text) {
  const chunks = [];
  let buf = '';
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    if (/^MR YASH|^Date$|^Value$|^DescriptionCheque|^Page  of \d/i.test(trimmed)) continue;
    if (trimmed === 'Date' || trimmed === 'Balance') continue;

    if (ROW_START.test(trimmed)) {
      if (buf) chunks.push(buf);
      buf = trimmed;
    } else if (buf && !/^DepositWithdrawalBalance$/i.test(trimmed)) {
      buf += trimmed;
    }
  }
  if (buf) chunks.push(buf);
  return chunks;
}

function shortenPayee(description) {
  if (!description) return undefined;
  const d = description.replace(/\s+/g, ' ').trim();

  const upi = d.match(/^UPI\/\d+\/([^/]+)/i);
  if (upi) return tidyLabel(upi[1]);

  if (/^ATM WITHDRAWAL/i.test(d)) return 'ATM withdrawal';

  if (/^PURCHASE /i.test(d)) {
    const m = d.match(/^PURCHASE\s+(.+?)\s+PUNE\s+IN/i) || d.match(/^PURCHASE\s+(.+?)\s+PUNE/i);
    return tidyLabel(m?.[1] || 'Card purchase');
  }

  if (/GROWW PAY SERVICES/i.test(d)) return 'GROWW (auto-debit)';
  if (/^NACH DR/i.test(d)) {
    if (/INDIAN BANK/i.test(d)) return 'Indian Bank (NACH)';
    return 'NACH debit';
  }

  if (/^NEFT /i.test(d)) {
    const m = d.match(/NEFT\s+[A-Z0-9]+(.+?)(?:HSBC BANK|BATCHID:|\/ACC\/)/i);
    if (m) return tidyLabel(m[1]);
    return 'NEFT transfer';
  }

  return tidyLabel(d.slice(0, 120));
}

/** Insert spaces where PDF glued words (CENTREINDIA → CENTRE INDIA). */
function tidyLabel(raw) {
  if (!raw) return undefined;
  let s = String(raw)
    .replace(/\s+/g, ' ')
    .replace(/([a-z])([A-Z])/g, '$1 $2')
    .replace(/([A-Z]{2,})([A-Z][a-z])/g, '$1 $2')
    .trim();
  if (s.length > 80) s = `${s.slice(0, 77)}…`;
  return s || undefined;
}

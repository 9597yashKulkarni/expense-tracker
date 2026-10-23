import { normalizeDate, parseAmount, directionFromText, isPlausibleTxnAmount } from './rowUtils.js';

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
      const balPop = popBalanceFromEnd(body.trim());
      if (balPop?.val != null) prevBalance = balPop.val;
      continue;
    }

    const extracted = extractTxnAndBalance(body, prevBalance);
    if (!extracted) continue;
    const { amount, balance, suffixLen } = extracted;
    if (!isPlausibleTxnAmount(amount)) continue;

    const description = body.slice(0, body.length - suffixLen).replace(/\s+/g, ' ').trim();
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

const MAX_REASONABLE_TXN_INR = 10_000_000;

/** Parse txn + running balance glued at row end (SCB PDF). */
export function extractTxnAndBalance(body, prevBalance = null) {
  const trimmed = body.trim();
  const balPop = popBalanceFromEnd(trimmed);
  if (!balPop?.val) return null;
  const txnPop = pickTxnAmount(balPop.rest.trim(), prevBalance, balPop.val);
  if (!txnPop?.val) return null;
  return {
    amount: txnPop.val,
    balance: balPop.val,
    suffixLen: txnPop.raw.length + balPop.raw.length,
  };
}

function pickTxnAmount(rest, prevBalance, newBalance) {
  const candidates = listTxnCandidates(rest);
  if (!candidates.length) return null;
  if (prevBalance != null) {
    const delta = Math.abs(newBalance - prevBalance);
    let best = candidates[0];
    let bestDiff = Math.abs(best.val - delta);
    for (const c of candidates.slice(1)) {
      const d = Math.abs(c.val - delta);
      if (d < bestDiff) {
        best = c;
        bestDiff = d;
      }
    }
    const tolerance = Math.max(0.05, delta * 0.035);
    if (bestDiff <= tolerance) return best;
    return null;
  }
  return candidates.reduce((a, b) => (a.val >= b.val ? a : b));
}

function listTxnCandidates(s) {
  const amountAtEnd =
    /^(\d{1,2},\d{3}\.\d{2}|\d,\d{3}\.\d{2}|\d{1,3}(?:,\d{3})+\.\d{2}|\d{1,7}\.\d{2})$/;
  const out = [];
  for (let i = 0; i < s.length; i += 1) {
    const suffix = s.slice(i);
    const m = suffix.match(amountAtEnd);
    if (!m) continue;
    const val = parseAmount(m[1]);
    if (!val || val > MAX_REASONABLE_TXN_INR) continue;
    out.push({ val, raw: m[1], rest: s.slice(0, i) });
  }
  return out;
}

/** Running balance: full Indian grouping at end of row. */
export function popBalanceFromEnd(s) {
  let m = s.match(/(\d{1,3}(?:,\d{3})+\.\d{2})$/);
  if (m) {
    const val = parseAmount(m[1]);
    if (val) return { val, raw: m[1], rest: s.slice(0, s.length - m[1].length) };
  }
  m = s.match(/(\d{1,9}\.\d{2})$/);
  if (m) {
    const val = parseAmount(m[1]);
    if (val) return { val, raw: m[1], rest: s.slice(0, s.length - m[1].length) };
  }
  return null;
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
    .replace(/CENTREINDIA/i, 'CENTRE INDIA')
    .replace(/LTDPUNE/i, 'LTD PUNE')
    .trim();
  if (s.length > 80) s = `${s.slice(0, 77)}…`;
  return s || undefined;
}

import { normalizeDate, parseAmount, directionFromText, isPlausibleTxnAmount } from './rowUtils.js';

const ROW_START = /^\d{1,2} [A-Za-z]{3} \d{4}\d{1,2} [A-Za-z]{3} \d{4}/;

/** SCB savings PDF table: Date | Value Date | Description | Cheque | Deposit | Withdrawal | Balance */
const SCB_TABLE_HEADER =
  /Description\s*Cheque|Deposit\s*Withdrawal\s*Balance|DepositWithdrawalBalance/i;

/**
 * Standard Chartered (SCBL) savings statements: duplicated dates, multi-line narration,
 * Deposit / Withdrawal / Balance columns glued at row end (see table header in PDF).
 */
export function parseScbText(text) {
  if (!/SCBL\d{7}|standard chartered/i.test(text)) return [];
  if (!SCB_TABLE_HEADER.test(text)) return [];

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

    const extracted = extractTxnAndBalance(body, prevBalance) ?? extractFromBalanceMovement(body, prevBalance);
    if (!extracted) {
      // An unreadable row must not leave a stale balance, or the next row's delta would span two rows.
      prevBalance = popBalanceFromEnd(body.trim())?.val ?? null;
      continue;
    }
    const { amount, balance, suffixLen } = extracted;
    if (!isPlausibleTxnAmount(amount)) {
      prevBalance = balance;
      continue;
    }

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

/**
 * Read Withdrawal/Deposit + Balance from the rightmost columns (not narration amounts).
 */
export function extractTxnAndBalance(body, prevBalance = null) {
  const trimmed = body.trim();
  const balPop = popBalanceFromEnd(trimmed);
  if (!balPop?.val) return null;

  const txnPop = popWithdrawalOrDepositColumn(balPop.rest.trim(), prevBalance, balPop.val);
  if (!txnPop?.val) return null;

  return {
    amount: txnPop.val,
    balance: balPop.val,
    suffixLen: txnPop.raw.length + balPop.raw.length,
  };
}

/**
 * Fallback when no suffix candidate matches: the running balance is authoritative, so with a known
 * previous balance the movement itself is the amount. Keeps one bad row from dropping its neighbours.
 */
export function extractFromBalanceMovement(body, prevBalance) {
  if (prevBalance == null) return null;
  const balPop = popBalanceFromEnd(body.trim());
  if (!balPop?.val) return null;
  const delta = Math.round(Math.abs(balPop.val - prevBalance) * 100) / 100;
  if (delta <= 0) return null;
  return { amount: delta, balance: balPop.val, suffixLen: balPop.raw.length };
}

/**
 * Withdrawal or Deposit column (left of Balance). PDF text glues narration digits to the amount;
 * when running balance is known, pick the suffix amount that matches |balance − prevBalance|.
 */
function popWithdrawalOrDepositColumn(s, prevBalance, newBalance) {
  const candidates = listWithdrawalDepositSuffixCandidates(s);
  if (!candidates.length) return null;

  if (prevBalance != null && newBalance != null) {
    const delta = Math.abs(newBalance - prevBalance);
    const tolerance = Math.max(0.05, delta * 0.035);
    let best = candidates[0];
    let bestDiff = Math.abs(best.val - delta);
    for (const c of candidates.slice(1)) {
      const d = Math.abs(c.val - delta);
      if (d < bestDiff) {
        best = c;
        bestDiff = d;
      }
    }
    if (bestDiff > tolerance) return null;
    return best;
  }

  const scb = candidates.find((c) => c.kind === 'scb');
  if (scb) return scb;
  if (candidates.length === 1) return candidates[0];
  return null;
}

function listWithdrawalDepositSuffixCandidates(s) {
  /** @type {{ val: number, raw: string, kind: string }[]} */
  const out = [];
  const tryPush = (m, kind, group = 1) => {
    if (!m) return;
    const val = parseAmount(m[group]);
    if (!val) return;
    if (out.some((x) => x.raw === m[0])) return;
    out.push({ val, raw: m[0], kind });
  };

  tryPush(s.match(/SCBL\d{7}(\d{1,2},\d{3}\.\d{2})$/), 'scb');
  tryPush(s.match(/SCBL\d{7}(\d,\d{3}\.\d{2})$/), 'scb');
  tryPush(s.match(/(\d,\d{3}\.\d{2})$/), 'inr');
  tryPush(s.match(/(\d{1,2},\d{3}\.\d{2})$/), 'inr');
  tryPush(s.match(/(\d{1,3}(?:,\d{3})+\.\d{2})$/), 'grouped');
  tryPush(s.match(/(\d{1,7}\.\d{2})$/), 'plain');

  return out;
}

/** Running balance: rightmost column in the statement table. */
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

  if (/ATM WITHDRAWAL/i.test(d)) return 'ATM withdrawal';

  if (/^PURCHASE /i.test(d)) {
    const m = d.match(/^PURCHASE\s+(.+?)\s+PUNE\s+IN/i) || d.match(/^PURCHASE\s+(.+?)\s+PUNE/i);
    return tidyLabel(m?.[1] || 'Card purchase');
  }

  if (/GROWW PAY SERVICES/i.test(d)) return 'GROWW (auto-debit)';
  if (/NACH\s*DR/i.test(d)) {
    if (/INDIAN BANK/i.test(d)) return 'Indian Bank (NACH)';
    return 'NACH debit';
  }

  if (/^NEFT /i.test(d)) {
    const m = d.match(/NEFT\s+[A-Z0-9]+(.+?)(?:HSBC BANK|BATCHID:|\/ACC\/)/i);
    if (m) return tidyLabel(m[1]);
    return 'NEFT transfer';
  }

  const withoutLeadingRef = d.replace(/^[A-Z0-9]{12,}\s*/, '');
  return tidyLabel((withoutLeadingRef || d).slice(0, 120));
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

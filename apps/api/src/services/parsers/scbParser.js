import { normalizeDate, parseAmount, directionFromText, isPlausibleTxnAmount } from './rowUtils.js';
import { PARSER_VERSION, suffixAmountCandidates } from './balanceChain.js';

const ROW_START = /^\d{1,2} [A-Za-z]{3} \d{4}\d{1,2} [A-Za-z]{3} \d{4}/;

/** SCB savings PDF table: Date | Value Date | Description | Cheque | Deposit | Withdrawal | Balance */
const SCB_TABLE_HEADER =
  /Description\s*Cheque|Deposit\s*Withdrawal\s*Balance|DepositWithdrawalBalance/i;

/**
 * Standard Chartered (SCBL) savings statements: duplicated dates, multi-line narration,
 * Deposit / Withdrawal / Balance columns glued at row end (see table header in PDF).
 */
export function parseScbText(text) {
  return parseScbStatement(text).rows;
}

/**
 * Parse one collapsed SCB row chunk. Shared by the statement parser and the re-parse job.
 * @returns {null | { kind: 'opening'|'unreadable'|'row', balance?: number|null, row?: object }}
 */
export function deriveScbChunk(chunk, prevBalance) {
  const header = chunk.match(/^(\d{1,2} [A-Za-z]{3} \d{4})(\d{1,2} [A-Za-z]{3} \d{4})/);
  if (!header) return null;

  const bookedAt = normalizeDate(header[1]);
  if (!bookedAt) return null;
  const body = chunk.slice(header[0].length);

  if (/BALANCE FORWARD/i.test(body)) {
    const balPop = popBalanceFromEnd(body.trim());
    return { kind: 'opening', balance: balPop?.val ?? null };
  }

  let viaMovement = false;
  let extracted = extractTxnAndBalance(body, prevBalance);
  if (!extracted) {
    extracted = extractFromBalanceMovement(body, prevBalance);
    viaMovement = extracted != null;
  }
  if (!extracted) {
    // An unreadable row must not leave a stale balance, or the next row's delta would span two rows.
    return { kind: 'unreadable', balance: popBalanceFromEnd(body.trim())?.val ?? null };
  }
  const { amount, balance, suffixLen } = extracted;
  if (!isPlausibleTxnAmount(amount)) return { kind: 'unreadable', balance };

  const description = body.slice(0, body.length - suffixLen).replace(/\s+/g, ' ').trim();
  let direction;
  if (prevBalance != null) {
    direction = balance > prevBalance ? 'credit' : 'debit';
    if (balance === prevBalance) direction = directionFromText(description, '');
  } else {
    direction = directionFromText(description, '');
  }

  const movement = prevBalance != null ? Math.round(Math.abs(balance - prevBalance) * 100) / 100 : null;
  let confidence = 'column';
  if (prevBalance != null) {
    if (viaMovement) confidence = 'movement';
    else confidence = Math.abs(movement - amount) < 0.005 ? 'chain' : 'printed';
  }
  return {
    kind: 'row',
    balance,
    row: {
      bookedAt,
      amount,
      direction,
      payee: shortenPayee(description),
      rawText: chunk.slice(0, 1500),
      bank: 'scb',
      parserVersion: PARSER_VERSION,
      prevBalance: prevBalance ?? null,
      balance,
      confidence,
    },
  };
}

/** Full statement parse with chain statistics (used for the upload summary). */
export function parseScbStatement(text) {
  const empty = { rows: [], stats: { chain: 0, movement: 0, printed: 0, column: 0, unreadable: 0 } };
  if (!/SCBL\d{7}|standard chartered/i.test(text)) return empty;
  if (!SCB_TABLE_HEADER.test(text)) return empty;

  const chunks = collapseScbStatement(text);
  const rows = [];
  const stats = { chain: 0, movement: 0, printed: 0, column: 0, unreadable: 0 };
  let prevBalance = null;
  let openingBalance = null;
  let closingBalance = null;

  for (const chunk of chunks) {
    const res = deriveScbChunk(chunk, prevBalance);
    if (!res) continue;
    if (res.kind === 'opening') {
      if (res.balance != null) {
        prevBalance = res.balance;
        openingBalance ??= res.balance;
      }
      continue;
    }
    if (res.kind === 'unreadable') {
      stats.unreadable += 1;
      prevBalance = res.balance;
      continue;
    }
    stats[res.row.confidence] += 1;
    rows.push(res.row);
    prevBalance = res.balance;
    closingBalance = res.balance;
  }

  return { rows, stats, openingBalance, closingBalance };
}

/** Re-derive a stored SCB chunk with the current parser (previous running balance optional). */
export function rederiveScbChunk(rawText, prevBalance) {
  const chunk = String(rawText).replace(/\r?\n/g, '').trim();
  const res = deriveScbChunk(chunk, prevBalance ?? null);
  if (!res) return { ok: false, reason: 'no_row_start' };
  if (res.kind !== 'row') return { ok: false, reason: 'unreadable' };
  const { row } = res;
  return {
    ok: true,
    amount: row.amount,
    direction: row.direction,
    payee: row.payee,
    bookedAt: row.bookedAt,
    balance: row.balance,
    confidence: row.confidence,
  };
}

/** Readings of the running balance printed at the end of a stored SCB chunk (glued text can be ambiguous). */
export function scbBalanceCandidates(rawText) {
  const chunk = String(rawText).replace(/\r?\n/g, '').trim();
  const header = chunk.match(/^(\d{1,2} [A-Za-z]{3} \d{4})(\d{1,2} [A-Za-z]{3} \d{4})/);
  if (!header) return [];
  const cands = suffixAmountCandidates(chunk.slice(header[0].length).trim(), { allowZero: true });
  return [...new Set(cands.map((c) => c.val))];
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

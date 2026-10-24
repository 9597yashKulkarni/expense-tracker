/** @typedef {{ bookedAt: string, amount: number, direction: 'debit'|'credit', payee?: string, note?: string, externalRef?: string, rawText?: string }} ImportRow */

const MONTH_ABBR = {
  jan: '01',
  feb: '02',
  mar: '03',
  apr: '04',
  may: '05',
  jun: '06',
  jul: '07',
  aug: '08',
  sep: '09',
  oct: '10',
  nov: '11',
  dec: '12',
};

export function normalizeDate(raw) {
  if (raw == null || raw === '') return null;
  if (raw instanceof Date) {
    if (Number.isNaN(raw.getTime())) return null;
    // Spreadsheet readers return local-midnight dates with small drift; +12h keeps the intended day.
    const d = new Date(raw.getTime() + 12 * 3600 * 1000);
    const p2 = (n) => String(n).padStart(2, '0');
    return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())}`;
  }
  if (typeof raw === 'number') {
    if (raw > 20000 && raw < 80000) {
      const ms = Math.round((raw - 25569) * 86400 * 1000);
      return new Date(ms).toISOString().slice(0, 10);
    }
    return null;
  }
  const s = String(raw).trim();
  const iso = s.match(/^(\d{4}-\d{2}-\d{2})(?:[T ]\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?$/);
  if (iso) return iso[1];
  const dmyText = s.match(/^(\d{1,2})[\s/-]*([A-Za-z]{3})[A-Za-z]*[\s/,-]*(\d{2,4})$/);
  if (dmyText) {
    const mon = MONTH_ABBR[dmyText[2].toLowerCase()];
    if (mon) {
      const y = dmyText[3].length === 2 ? (Number(dmyText[3]) > 50 ? `19${dmyText[3]}` : `20${dmyText[3]}`) : dmyText[3];
      return `${y}-${mon}-${dmyText[1].padStart(2, '0')}`;
    }
  }
  const mdyText = s.match(/^([A-Za-z]{3})[A-Za-z]*\s+(\d{1,2}),?\s+(\d{4})$/);
  if (mdyText) {
    const mon = MONTH_ABBR[mdyText[1].toLowerCase()];
    if (mon) return `${mdyText[3]}-${mon}-${mdyText[2].padStart(2, '0')}`;
  }
  const parts = s.split(/[/-]/);
  if (parts.length === 3 && parts.every((p) => /^\d+$/.test(p))) {
    if (parts[0].length === 4) {
      return `${parts[0]}-${parts[1].padStart(2, '0')}-${parts[2].padStart(2, '0')}`;
    }
    if (parts[2].length === 4) {
      return `${parts[2]}-${parts[1].padStart(2, '0')}-${parts[0].padStart(2, '0')}`;
    }
    if (parts[2].length === 2) {
      const y = Number(parts[2]) > 50 ? `19${parts[2]}` : `20${parts[2]}`;
      return `${y}-${parts[1].padStart(2, '0')}-${parts[0].padStart(2, '0')}`;
    }
  }
  return null;
}

/** Matches PostgreSQL NUMERIC(14,2) upper bound for imports. */
export const MAX_IMPORT_TXN_INR = 999_999_999_999.99;

export function isPlausibleTxnAmount(amount) {
  return typeof amount === 'number' && Number.isFinite(amount) && amount > 0 && amount <= MAX_IMPORT_TXN_INR;
}

export function parseAmount(raw) {
  if (raw == null) return null;
  const s = String(raw).replace(/[,₹\s]/g, '').replace(/[^\d.-]/g, '');
  const n = parseFloat(s);
  if (!Number.isFinite(n) || n <= 0) return null;
  return Math.abs(n);
}

export function directionFromText(text, amountRaw) {
  const t = (text || '').toLowerCase();
  if (/\bcr\b|credit|credited|received|deposited/.test(t)) return 'credit';
  if (/\bdr\b|debit|debited|spent|paid|purchase/.test(t)) return 'debit';
  if (String(amountRaw).includes('-')) return 'debit';
  if (String(amountRaw).includes('+')) return 'credit';
  return 'debit';
}

const compactName = (h) => String(h ?? '').toLowerCase().replace(/[^a-z0-9]/g, '');

/**
 * Map one spreadsheet/CSV header cell to a column role. Handles the names bank exports use:
 * HDFC "Withdrawal Amt." / "Deposit Amt." / "Closing Balance", ICICI "Transaction Remarks" /
 * "Withdrawal Amount (INR)", SBI "Txn Date" / "Debit" / "Credit", Axis "Tran Date" / "Particulars",
 * Kotak "Withdrawal(Dr)/Deposit(Cr)", generic "Dr/Cr".
 */
export function classifyHeader(h) {
  const c = compactName(h);
  if (!c) return null;
  if (/^(drcr|crdr|dbcr|crdb|type|txntype|transactiontype|direction|debitcredit|creditdebit|debitcreditindicator)$/.test(c)) return 'direction';
  if (c.includes('value') && (c.includes('date') || c.endsWith('dt'))) return 'valueDate';
  if (c.includes('balance') || c === 'bal' || c === 'runningbalance') return 'balance';
  if (c.includes('withdrawal') && c.includes('deposit')) return 'combined';
  if (c.includes('debit') && c.includes('credit')) return 'combined';
  if (c.includes('date') || c === 'dt' || c === 'trandt' || c === 'txndt') return 'date';
  if (c.includes('withdrawal') || /^(debit|debits|dr|debitamount|debitamt|paidout|moneyout|withdrawals)$/.test(c) || c.startsWith('debit')) return 'withdrawal';
  if (c.includes('deposit') || /^(credit|credits|cr|creditamount|creditamt|paidin|moneyin)$/.test(c) || c.startsWith('credit')) return 'deposit';
  if (c.includes('amount') || c.includes('amt')) return 'amount';
  if (/(narration|particulars|description|details|transactionremarks|payee|merchant|transactiondetails)/.test(c)) return 'payee';
  if (c.includes('remark') || c.includes('note')) return 'note';
  if (c.includes('chq') || c.includes('cheque') || c.includes('refno') || c.includes('reference') || c.includes('utr')) return 'ref';
  return null;
}

function mapHeaderRow(cells) {
  /** @type {Record<string, number>} */
  const map = {};
  cells.forEach((cell, i) => {
    const role = classifyHeader(cell);
    if (role && map[role] == null) map[role] = i;
  });
  return map;
}

function headerLooksUsable(map) {
  return map.date != null && (map.amount != null || map.withdrawal != null || map.deposit != null || map.combined != null);
}

/** {value, marker} from a cell like "1,500.00", "1,500.00(Dr)", "-500", 1500. */
export function parseAmountCell(raw) {
  if (raw == null || raw === '') return { value: null, marker: null };
  if (typeof raw === 'number') {
    return { value: Number.isFinite(raw) && raw !== 0 ? Math.abs(raw) : null, marker: raw < 0 ? 'debit' : null };
  }
  const s = String(raw).trim();
  const marker = /\bcr\b|\(cr\)|cr\.?$/i.test(s) ? 'credit' : /\bdr\b|\(dr\)|dr\.?$/i.test(s) ? 'debit' : null;
  const value = parseAmount(s);
  const signed = /^\(?-/.test(s) || /^-/.test(s.replace(/[₹\s]/g, ''));
  return { value, marker: marker ?? (signed ? 'debit' : null) };
}

function parseBalanceCell(raw) {
  if (raw == null || raw === '') return null;
  if (typeof raw === 'number') return Number.isFinite(raw) ? raw : null;
  const s = String(raw).trim();
  const cleaned = s.replace(/[,₹\s]/g, '').replace(/\(?(cr|dr)\)?\.?$/i, '').replace(/[^\d.-]/g, '');
  const n = parseFloat(cleaned);
  if (!Number.isFinite(n)) return null;
  return /\bdr\b|\(dr\)|dr\.?$/i.test(s) ? -Math.abs(n) : n;
}

function toStoredCell(v) {
  if (v instanceof Date) return normalizeDate(v) ?? '';
  if (v == null) return '';
  return String(v).slice(0, 200);
}

function objectsToArrays(data) {
  const keys = [];
  for (const row of data) {
    if (row && typeof row === 'object') for (const k of Object.keys(row)) if (!keys.includes(k)) keys.push(k);
  }
  return [keys, ...data.filter((r) => r && typeof r === 'object').map((r) => keys.map((k) => r[k]))];
}

/**
 * Map loose table rows (array of arrays or objects) to ImportRow[].
 * The header row may follow title rows (bank exports). When a Balance column exists the running
 * balance validates / decides the direction, and supplies the amount when it is unreadable.
 * @param {unknown[]} data
 * @param {{ prevBalance?: number|null }} [opts]
 */
export function rowsFromTable(data, opts = {}) {
  /** @type {ImportRow[]} */
  const out = [];
  if (!data?.length) return out;

  const table = Array.isArray(data[0]) ? data : objectsToArrays(data);

  let headerIdx = -1;
  /** @type {Record<string, number>} */
  let map = {};
  for (let r = 0; r < Math.min(table.length, 40); r++) {
    if (!Array.isArray(table[r])) continue;
    const m = mapHeaderRow(table[r]);
    if (headerLooksUsable(m)) {
      headerIdx = r;
      map = m;
      break;
    }
  }
  let headerCells = [];
  let start = 0;
  if (headerIdx >= 0) {
    start = headerIdx + 1;
    headerCells = table[headerIdx].map(toStoredCell);
  } else {
    map = { date: 0, amount: 1, payee: 2 };
  }

  let prev = opts.prevBalance ?? null;
  for (let r = start; r < table.length; r++) {
    const row = table[r];
    if (!Array.isArray(row)) continue;
    const res = rowFromCells(row, map, prev, headerCells);
    if (res.balance != null) prev = res.balance;
    if (res.row) out.push(res.row);
  }
  return out;
}

export function rowFromCells(row, map, prev, headerCells = []) {
  const balance = map.balance != null ? parseBalanceCell(row[map.balance]) : null;
  const bookedAt = normalizeDate(row[map.date]);
  if (!bookedAt) return { row: null, balance };

  const payeeRaw = map.payee != null ? row[map.payee] : null;
  const noteRaw = map.note != null ? row[map.note] : null;
  const dirRaw = map.direction != null ? row[map.direction] : '';
  const payeeText = payeeRaw != null && payeeRaw !== '' ? String(payeeRaw) : noteRaw != null ? String(noteRaw) : '';

  let amount = null;
  /** @type {'debit'|'credit'|null} */
  let direction = null;
  let amtRaw = null;
  let explicit = false;

  const w = map.withdrawal != null ? parseAmountCell(row[map.withdrawal]).value : null;
  const d = map.deposit != null ? parseAmountCell(row[map.deposit]).value : null;
  if (w || d) {
    if (w && d) {
      amount = Math.max(w, d);
      direction = d >= w ? 'credit' : 'debit';
    } else if (w) {
      amount = w;
      direction = 'debit';
    } else {
      amount = d;
      direction = 'credit';
    }
    explicit = true;
  } else {
    const cellIdx = map.combined ?? map.amount;
    if (cellIdx != null) {
      amtRaw = row[cellIdx];
      const cell = parseAmountCell(amtRaw);
      amount = cell.value;
      const dirText = String(dirRaw ?? '').trim();
      if (dirText) direction = directionFromText(dirText, '');
      else direction = cell.marker;
      explicit = direction != null;
    }
  }

  const prevC = prev == null ? null : Math.round(prev * 100);
  const balC = balance == null ? null : Math.round(balance * 100);
  let chained = false;
  if (prevC != null && balC != null && balC !== prevC) {
    const moveC = Math.abs(balC - prevC);
    const moveDir = balC > prevC ? 'credit' : 'debit';
    if (!amount) {
      amount = moveC / 100;
      direction = moveDir;
      chained = true;
    } else if (Math.round(amount * 100) === moveC) {
      direction = moveDir;
      chained = true;
    }
  }

  if (!amount) return { row: null, balance };
  if (!direction) direction = directionFromText(`${dirRaw} ${payeeText}`, amtRaw);

  const stored = row.map(toStoredCell);
  return {
    balance,
    row: {
      bookedAt,
      amount,
      direction,
      payee: payeeText ? payeeText.replace(/\s+/g, ' ').trim().slice(0, 200) : undefined,
      note: payeeRaw && noteRaw ? String(noteRaw).slice(0, 500) : undefined,
      rawText: `@xl ${JSON.stringify({ h: headerCells, r: stored })}`.slice(0, 1800),
      prevBalance: prev ?? null,
      balance,
      confidence: chained ? 'chain' : explicit ? 'explicit' : 'heuristic',
    },
  };
}

/** Re-derive a spreadsheet row from the "@xl {h, r}" raw text stored at import time. */
export function rederiveFromTableRaw(rawText, prevBalance = null) {
  const m = String(rawText || '').match(/^@xl (\{.*\})\s*$/s);
  if (!m) return { ok: false, reason: 'not_spreadsheet_raw' };
  let parsed;
  try {
    parsed = JSON.parse(m[1]);
  } catch {
    return { ok: false, reason: 'raw_text_truncated' };
  }
  const map = mapHeaderRow(parsed.h || []);
  if (!headerLooksUsable(map)) return { ok: false, reason: 'no_header' };
  const { row } = rowFromCells(parsed.r || [], map, prevBalance, parsed.h || []);
  if (!row) return { ok: false, reason: 'unreadable' };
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

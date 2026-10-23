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
  if (!raw) return null;
  const s = String(raw).trim();
  if (/^\d{4}-\d{2}-\d{2}$/.test(s)) return s;
  const dmyText = s.match(/^(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})$/);
  if (dmyText) {
    const mon = MONTH_ABBR[dmyText[2].toLowerCase()];
    if (mon) {
      return `${dmyText[3]}-${mon}-${dmyText[1].padStart(2, '0')}`;
    }
  }
  const parts = s.split(/[/-]/);
  if (parts.length === 3) {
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

/**
 * Map loose table rows (array of arrays or objects) to ImportRow[].
 */
export function rowsFromTable(data) {
  /** @type {ImportRow[]} */
  const out = [];
  if (!data?.length) return out;

  const first = data[0];
  let start = 0;
  /** @type {Record<string, number>} */
  let header = {};

  if (Array.isArray(first)) {
    const headers = first.map((h) => String(h || '').toLowerCase().trim());
    start = 1;
    headers.forEach((h, i) => {
      if (h.includes('date') && !h.includes('value')) header.date = i;
      if (h.includes('value') && h.includes('date')) header.valueDate = i;
      if (h.includes('amount') || h.includes('amt')) header.amount = i;
      if (h.includes('withdrawal') || h.includes('withdraw')) header.withdrawal = i;
      if (h.includes('deposit')) header.deposit = i;
      if (h.includes('balance')) header.balance = i;
      if (h.includes('direction') || h === 'dr/cr') header.direction = i;
      if (h.includes('payee') || h.includes('description') || h.includes('narration') || h.includes('particular')) {
        header.payee = i;
      }
      if (h.includes('note') || h.includes('remark')) header.note = i;
    });
    const hasSplitAmounts = header.withdrawal != null || header.deposit != null;
    if (header.date == null || (header.amount == null && !hasSplitAmounts)) {
      start = 0;
      header = { date: 0, amount: 1, payee: 2 };
    }
    for (let r = start; r < data.length; r++) {
      const row = data[r];
      if (!Array.isArray(row)) continue;
      pushRow(out, row, header);
    }
  } else {
    for (const row of data) {
      if (!row || typeof row !== 'object') continue;
      const keys = Object.keys(row);
      const findKey = (pred) => keys.find((k) => pred(k.toLowerCase()));
      const dateK = findKey((k) => k.includes('date'));
      const amtK = findKey((k) => k.includes('amount') || k.includes('amt'));
      const payeeK = findKey((k) =>
        k.includes('payee') || k.includes('desc') || k.includes('narration') || k.includes('particular'),
      );
      const dirK = findKey((k) => k.includes('direction') || k.includes('dr'));
      const fakeHeader = {
        date: dateK ? keys.indexOf(dateK) : 0,
        amount: amtK ? keys.indexOf(amtK) : 1,
        payee: payeeK ? keys.indexOf(payeeK) : 2,
        direction: dirK ? keys.indexOf(dirK) : -1,
      };
      const arr = keys.map((k) => row[k]);
      pushRow(out, arr, fakeHeader, row);
    }
  }
  return out;
}

function pushRow(out, row, header, obj) {
  const dateRaw = obj?.date ?? row[header.date];
  const bookedAt = normalizeDate(dateRaw);
  if (!bookedAt) return;

  const payeeRaw = obj?.payee ?? obj?.description ?? row[header.payee];
  const dirRaw = header.direction >= 0 ? row[header.direction] : '';

  let amount = null;
  let direction = 'debit';
  const withdrawalRaw = header.withdrawal != null ? row[header.withdrawal] : null;
  const depositRaw = header.deposit != null ? row[header.deposit] : null;
  const withdrawal = parseAmount(withdrawalRaw);
  const deposit = parseAmount(depositRaw);

  if (withdrawal || deposit) {
    if (withdrawal && deposit) {
      amount = Math.max(withdrawal, deposit);
      direction = deposit >= withdrawal ? 'credit' : 'debit';
    } else if (withdrawal) {
      amount = withdrawal;
      direction = 'debit';
    } else {
      amount = deposit;
      direction = 'credit';
    }
  } else {
    const amtRaw = obj?.amount ?? row[header.amount];
    amount = parseAmount(amtRaw);
    direction = directionFromText(`${dirRaw} ${payeeRaw}`, amtRaw);
  }

  if (!amount) return;
  out.push({
    bookedAt,
    amount,
    direction,
    payee: payeeRaw ? String(payeeRaw).slice(0, 200) : undefined,
    note: obj?.note ? String(obj.note).slice(0, 500) : undefined,
    rawText: [dateRaw, payeeRaw, amount].filter(Boolean).join(' | '),
  });
}

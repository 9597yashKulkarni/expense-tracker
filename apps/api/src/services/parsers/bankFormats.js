/**
 * Per-bank statement layouts for the shared balance-chain parser (balanceChain.js) plus bank detection.
 * Layouts are taken from the publicly known savings-account statement formats; real statements vary
 * slightly by channel (netbanking / mobile / branch), so every layout is matched on header *words*
 * (whitespace and punctuation ignored) and tolerates both spaced and glued pdf-parse output.
 */

const compact = (s) => String(s).toLowerCase().replace(/[^a-z0-9]/g, '');

function firstAmountAfter(text, lineRe) {
  const lines = String(text).split(/\r?\n/);
  for (let i = 0; i < lines.length - 1; i++) {
    if (!lineRe(compact(lines[i]))) continue;
    for (let j = i + 1; j < Math.min(lines.length, i + 4); j++) {
      const m = lines[j].match(/(\d{1,3}(?:,\d{2,3})*,\d{3}\.\d{2}|\d+\.\d{2})/);
      if (m) return parseFloat(m[1].replace(/,/g, ''));
    }
  }
  return null;
}

/** @type {import('./balanceChain.js').BankFormat[]} */
export const BANK_FORMATS = [
  {
    id: 'hdfc',
    label: 'HDFC Bank',
    brand: /hdfc\s*bank|HDFC0\d{6}/i,
    headerSets: [
      { tokens: ['narration', 'withdrawalamt', 'closingbalance'] },
      { tokens: ['narration', 'chqrefno', 'depositamt'] },
    ],
    headerTokens: [
      'date',
      'narration',
      'chqrefno',
      'chq',
      'refno',
      'valuedt',
      'withdrawalamt',
      'depositamt',
      'closingbalance',
    ],
    endLine: /^(?:statement\s*summary|generated\s*(?:on|by)|hdfc\s*bank\s*limited|closing\s*balance\s*includes|state\s*account\s*branch)/i,
    summaryOpening: (text) =>
      firstAmountAfter(text, (c) => c.includes('openingbalance') && c.includes('closingbal')),
  },
  {
    id: 'icici',
    label: 'ICICI Bank',
    serial: true,
    brand: /icici\s*bank|ICIC0\d{6}/i,
    headerSets: [
      { tokens: ['transactionremarks', 'withdrawalamount', 'depositamount'] },
      { tokens: ['transactionremarks', 'chequenumber', 'balance'] },
      { tokens: ['transactiondate', 'valuedate', 'description', 'debit', 'credit', 'balance'], needsBrand: true },
      { tokens: ['transactiondate', 'description', 'refno', 'debit', 'credit', 'balance'], needsBrand: true },
    ],
    headerTokens: [
      'sno',
      'valuedate',
      'transactiondate',
      'chequenumber',
      'transactionremarks',
      'withdrawalamountinr',
      'depositamountinr',
      'balanceinr',
      'description',
      'refnochequeno',
      'refno',
      'debit',
      'credit',
      'balance',
    ],
    endLine: /^(?:legends|total\s*:|page\s*total|closing\s*balance|statement\s*summary)/i,
  },
  {
    id: 'sbi',
    label: 'State Bank of India',
    brand: /state\s*bank\s*of\s*india|SBIN0\d{6,}|\bSBI\b/i,
    headerSets: [
      { tokens: ['txndate', 'valuedate', 'description', 'debit', 'credit', 'balance'] },
      { tokens: ['txndate', 'description', 'refno', 'debit', 'credit'] },
      { tokens: ['details', 'refno', 'debit', 'credit', 'balance'], needsBrand: true },
    ],
    headerTokens: [
      'txndate',
      'valuedate',
      'description',
      'details',
      'refnochequeno',
      'refno',
      'chequeno',
      'debit',
      'credit',
      'balance',
    ],
    endLine: /^(?:please\s*do\s*not\s*share|this\s*is\s*a\s*computer|closing\s*balance|statement\s*summary|\*\*\*)/i,
  },
  {
    id: 'axis',
    label: 'Axis Bank',
    brand: /axis\s*bank|UTIB0\d{6}/i,
    headerSets: [
      { tokens: ['trandate', 'chqno', 'particulars', 'debit', 'credit', 'balance'] },
      { tokens: ['particulars', 'debit', 'credit', 'balance', 'initbr'] },
    ],
    headerTokens: [
      'trandate',
      'chqno',
      'particulars',
      'debit',
      'credit',
      'balance',
      'initbr',
      'initbr.',
      'sol',
    ],
    junkTail: /(?<=\.\d{2})\s*\d{3,6}\s*$/,
    endLine: /^(?:opening\s*balance\s*:?\s*debit|closing\s*balance|transaction\s*total|registered\s*office|unless\s*the\s*constituent|\*\*\*)/i,
  },
  {
    id: 'kotak',
    label: 'Kotak Mahindra Bank',
    brand: /kotak\s*mahindra|KKBK0\d{6}/i,
    headerSets: [
      { tokens: ['narration', 'chqrefno', 'withdrawaldr', 'depositcr'] },
      { tokens: ['narration', 'withdrawal', 'deposit', 'balance'], needsBrand: true },
    ],
    headerTokens: [
      'date',
      'narration',
      'chqrefno',
      'chqrefno.',
      'withdrawaldr',
      'depositcr',
      'withdrawaldrdepositcr',
      'balance',
    ],
    endLine: /^(?:statement\s*summary|closing\s*balance|opening\s*balance\s*:|end\s*of\s*statement|kotak\s*mahindra\s*bank\s*limited)/i,
  },
];

const SCB_BRAND = /SCBL\d{7}|standard chartered/i;
const SCB_HEADER = /Description\s*Cheque|Deposit\s*Withdrawal\s*Balance|DepositWithdrawalBalance/i;

export const BANK_LABELS = {
  scb: 'Standard Chartered',
  ...Object.fromEntries(BANK_FORMATS.map((f) => [f.id, f.label])),
  generic: 'Unrecognised layout',
  excel: 'Spreadsheet',
  email: 'Bank alert email',
  unknown: 'Unknown',
};

export function formatById(id) {
  return BANK_FORMATS.find((f) => f.id === id) ?? null;
}

/**
 * Score each known bank from branding text and the table header. Both signals matter:
 * branding alone (e.g. "HDFC" in a narration) is weak, a header alone is only trusted for
 * layouts whose header is bank specific.
 * @returns {{ bank: string, label: string, score: number, brand: boolean, header: boolean, layout?: string }[]}
 */
export function detectBanks(text) {
  const body = String(text || '');
  const c = compact(body);
  const out = [];

  const scbBrand = SCB_BRAND.test(body);
  const scbHeader = SCB_HEADER.test(body);
  if (scbBrand || scbHeader) {
    out.push({
      bank: 'scb',
      label: BANK_LABELS.scb,
      score: (scbBrand ? 1 : 0) + (scbHeader ? 2 : 0),
      brand: scbBrand,
      header: scbHeader,
    });
  }

  for (const f of BANK_FORMATS) {
    const brand = f.brand.test(body);
    let headerIdx = -1;
    f.headerSets.forEach((set, i) => {
      if (headerIdx >= 0) return;
      if (set.needsBrand && !brand) return;
      if (set.tokens.every((t) => c.includes(t))) headerIdx = i;
    });
    const header = headerIdx >= 0;
    if (!brand && !header) continue;
    out.push({
      bank: f.id,
      label: f.label,
      score: (brand ? 1 : 0) + (header ? 2 : 0),
      brand,
      header,
      layout: header ? `${f.id}-${headerIdx + 1}` : undefined,
    });
  }
  return out.sort((a, b) => b.score - a.score);
}

export function detectBank(text) {
  return detectBanks(text)[0] ?? null;
}

import { BANK_LABELS } from './bankFormats.js';

const cents = (n) => Math.round(n * 100);

/**
 * Dry-run summary shown on the upload preview: which bank was detected, how it was detected, how many
 * rows were validated against the running balance and whether the statement reconciles.
 * @param {{ rows: any[], bank: string, detection?: any, stats?: any, openingBalance?: number|null,
 *   closingBalance?: number|null, format?: string }} p
 */
export function buildParseSummary({ rows, bank, detection, stats, openingBalance, closingBalance, format }) {
  let debitC = 0;
  let creditC = 0;
  let debitN = 0;
  let creditN = 0;
  let first = null;
  let last = null;
  for (const r of rows) {
    if (r.direction === 'credit') {
      creditC += cents(r.amount);
      creditN += 1;
    } else {
      debitC += cents(r.amount);
      debitN += 1;
    }
    if (!first || r.bookedAt < first) first = r.bookedAt;
    if (!last || r.bookedAt > last) last = r.bookedAt;
  }

  const s = stats ?? { chain: 0, movement: 0, printed: 0, column: 0, unreadable: 0 };
  const checked = s.chain ?? 0;
  const mismatched = (s.movement ?? 0) + (s.printed ?? 0);
  const total = rows.length;

  let opening = openingBalance ?? null;
  if (opening == null && rows.length && rows[0].prevBalance != null) opening = rows[0].prevBalance;
  if (opening == null && rows.length && rows[0].balance != null) {
    // Derived from the first row's own balance; valid when its direction was read correctly.
    const signed = rows[0].direction === 'credit' ? rows[0].amount : -rows[0].amount;
    opening = Math.round((rows[0].balance - signed) * 100) / 100;
  }
  const closing = closingBalance ?? null;
  let reconciles = null;
  if (opening != null && closing != null && total) {
    reconciles = cents(opening) + creditC - debitC === cents(closing);
  }

  const warnings = [];
  if (s.unreadable) warnings.push(`${s.unreadable} row(s) in the table could not be read and were left out.`);
  if (mismatched) {
    warnings.push(
      `${mismatched} row(s) did not match the running balance; their amount was taken from the balance movement or the printed column.`,
    );
  }
  if (s.column && (s.chain || s.movement || s.printed)) {
    warnings.push(`${s.column} row(s) had no earlier balance to check against.`);
  }
  if (reconciles === false) {
    warnings.push('Opening balance + credits - debits does not equal the closing balance; some rows may be missing or misread.');
  }
  if (bank === 'generic' || bank === 'legacy') {
    warnings.push('Layout not recognised; rows were read with generic line rules. Check the amounts before saving.');
  }

  let confidence = 'low';
  if (total && checked / total >= 0.9 && reconciles !== false) confidence = 'high';
  else if (total && (checked + mismatched) / total >= 0.5) confidence = 'medium';

  return {
    bank,
    bankLabel: BANK_LABELS[bank] ?? bank,
    format: format ?? 'pdf',
    detectedBy: detection
      ? { brandText: !!detection.brand, tableHeader: !!detection.header, layout: detection.layout ?? null }
      : null,
    confidence,
    parsed: total,
    debits: { count: debitN, total: debitC / 100 },
    credits: { count: creditN, total: creditC / 100 },
    firstDate: first,
    lastDate: last,
    openingBalance: opening,
    closingBalance: closing,
    balanceChecked: checked,
    balanceMismatches: mismatched,
    withoutBalanceCheck: s.column ?? 0,
    unreadable: s.unreadable ?? 0,
    reconciles,
    warnings,
  };
}

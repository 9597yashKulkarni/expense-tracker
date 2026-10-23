import { query } from '../db.js';
import { fingerprintFromRow } from './dedupe.js';
import { insertTransaction } from './insertTransaction.js';
import { isPlausibleTxnAmount } from './parsers/rowUtils.js';

/**
 * Import normalized statement rows into an account.
 * @param {object} opts
 * @param {string} opts.userId
 * @param {string} opts.accountId
 * @param {Array} opts.rows
 * @param {boolean} opts.incremental
 * @param {'statement'|'email'|'import'} opts.source
 */
export async function importStatementBatch({ userId, accountId, rows, incremental = true, source = 'statement' }) {
  const acc = await query(
    'SELECT id, last_import_fingerprint FROM financial_accounts WHERE id = $1 AND user_id = $2',
    [accountId, userId],
  );
  if (!acc.rows.length) {
    throw Object.assign(new Error('Invalid account'), { status: 400 });
  }

  const sorted = [...rows].sort((a, b) => a.bookedAt.localeCompare(b.bookedAt));
  let startIdx = 0;
  const watermark = acc.rows[0].last_import_fingerprint;
  if (incremental && watermark) {
    const idx = sorted.findIndex((row) => fingerprintFromRow(userId, accountId, row) === watermark);
    if (idx >= 0) startIdx = idx + 1;
  }

  const slice = sorted.slice(startIdx);
  let inserted = 0;
  let duplicates = 0;
  let needsReview = 0;
  let rejected = 0;
  let lastFingerprint = watermark;

  for (const row of slice) {
    if (!isPlausibleTxnAmount(row.amount)) {
      rejected += 1;
      continue;
    }
    const result = await insertTransaction(userId, {
      accountId,
      bookedAt: row.bookedAt,
      amount: row.amount,
      direction: row.direction,
      payee: row.payee,
      note: row.note,
      rawText: row.rawText ?? row.note ?? row.payee,
      source,
      externalRef: row.externalRef,
    });
    if (result.status === 'inserted') {
      inserted += 1;
      if (!result.categoryId) needsReview += 1;
      lastFingerprint = result.dedupeKey;
    } else if (result.status === 'duplicate') {
      duplicates += 1;
      lastFingerprint = result.dedupeKey;
    }
  }

  if (sorted.length) {
    lastFingerprint = fingerprintFromRow(userId, accountId, sorted[sorted.length - 1]);
  }
  if (lastFingerprint) {
    await query(
      'UPDATE financial_accounts SET last_import_fingerprint = $2 WHERE id = $1 AND user_id = $3',
      [accountId, lastFingerprint, userId],
    );
  }

  return {
    inserted,
    duplicates,
    rejected,
    skippedBeforeWatermark: startIdx,
    needsReview,
    processed: slice.length,
    parsed: rows.length,
  };
}

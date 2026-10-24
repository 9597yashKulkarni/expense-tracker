import { query } from '../db.js';
import { fingerprintFromRow } from './dedupe.js';
import { createCategorizeContext } from './categorize.js';
import { insertTransaction } from './insertTransaction.js';
import { closingBalanceFromRows, recordImportBalance } from './balances.js';
import { runTransferDetection } from './transfers.js';
import { isPlausibleTxnAmount } from './parsers/rowUtils.js';

/**
 * Import normalized statement rows into an account.
 * @param {object} opts
 * @param {string} opts.userId
 * @param {string} opts.accountId
 * @param {Array} opts.rows
 * @param {boolean} opts.incremental
 * @param {boolean} [opts.replace] delete this account's earlier statement rows in the file's date range first (categories are carried over)
 * @param {'statement'|'email'|'import'} opts.source
 */
function withOccurrences(userId, accountId, sortedRows) {
  const seen = new Map();
  return sortedRows.map((row) => {
    const base = fingerprintFromRow(userId, accountId, row);
    const occurrence = seen.get(base) ?? 0;
    seen.set(base, occurrence + 1);
    return { ...row, occurrence, fingerprint: occurrence ? fingerprintFromRow(userId, accountId, { ...row, occurrence }) : base };
  });
}

async function removeEarlierStatementRows(userId, accountId, sorted) {
  const from = sorted[0].bookedAt;
  const to = sorted[sorted.length - 1].bookedAt;
  const removed = await query(
    `DELETE FROM transactions
     WHERE user_id = $1 AND account_id = $2 AND source = 'statement'
       AND booked_at BETWEEN $3::date AND $4::date
     RETURNING to_char(booked_at, 'YYYY-MM-DD') AS booked_at, direction, payee, category_id`,
    [userId, accountId, from, to],
  );
  const carried = new Map();
  for (const r of removed.rows) {
    if (!r.category_id) continue;
    const key = `${r.booked_at}|${r.direction}|${r.payee || ''}`;
    carried.set(key, [...(carried.get(key) ?? []), r.category_id]);
  }
  return { removedCount: removed.rowCount, carried };
}

export async function importStatementBatch({
  userId,
  accountId,
  rows,
  incremental = true,
  replace = false,
  source = 'statement',
}) {
  const acc = await query(
    'SELECT id, last_import_fingerprint FROM financial_accounts WHERE id = $1 AND user_id = $2',
    [accountId, userId],
  );
  if (!acc.rows.length) {
    throw Object.assign(new Error('Invalid account'), { status: 400 });
  }

  const sorted = withOccurrences(
    userId,
    accountId,
    [...rows].sort((a, b) => a.bookedAt.localeCompare(b.bookedAt)),
  );
  let startIdx = 0;
  const watermark = acc.rows[0].last_import_fingerprint;
  if (incremental && !replace && watermark) {
    const idx = sorted.findIndex((row) => row.fingerprint === watermark);
    if (idx >= 0) startIdx = idx + 1;
  }

  let replaced = 0;
  let carried = new Map();
  if (replace && sorted.length) {
    ({ removedCount: replaced, carried } = await removeEarlierStatementRows(userId, accountId, sorted));
  }

  const slice = sorted.slice(startIdx);
  let inserted = 0;
  let duplicates = 0;
  let needsReview = 0;
  let rejected = 0;
  let lastFingerprint = watermark;
  const parserMeta = [];
  const categorizeCtx = createCategorizeContext(userId, { bulk: true });

  for (const row of slice) {
    if (!isPlausibleTxnAmount(row.amount)) {
      rejected += 1;
      continue;
    }
    const carryKey = `${row.bookedAt}|${row.direction}|${row.payee || ''}`;
    const carriedCategory = carried.get(carryKey)?.shift() ?? null;
    const result = await insertTransaction(userId, {
      accountId,
      categoryId: carriedCategory,
      occurrence: row.occurrence,
      categorizeCtx,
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
      if (row.bank) parserMeta.push([result.id, row.bank, row.parserVersion ?? null, row.prevBalance ?? null]);
    } else if (result.status === 'duplicate') {
      duplicates += 1;
      lastFingerprint = result.dedupeKey;
    }
  }

  if (parserMeta.length) {
    // Parser provenance lets the re-check job re-derive these rows from raw_text later.
    try {
      await query(
        `UPDATE transactions t
            SET parser_bank = v.bank, parser_version = v.ver, prev_balance = v.prev
           FROM unnest($1::uuid[], $2::text[], $3::int[], $4::numeric[]) AS v(id, bank, ver, prev)
          WHERE t.id = v.id AND t.user_id = $5`,
        [
          parserMeta.map((m) => m[0]),
          parserMeta.map((m) => m[1]),
          parserMeta.map((m) => m[2]),
          parserMeta.map((m) => m[3]),
          userId,
        ],
      );
    } catch (e) {
      if (e.code !== '42703') throw e; // migration 007 not applied yet
    }
  }

  if (sorted.length) {
    lastFingerprint = sorted[sorted.length - 1].fingerprint;
  }
  if (lastFingerprint) {
    await query(
      'UPDATE financial_accounts SET last_import_fingerprint = $2 WHERE id = $1 AND user_id = $3',
      [accountId, lastFingerprint, userId],
    );
  }

  const closing = closingBalanceFromRows(rows);
  if (closing) await recordImportBalance(userId, accountId, closing.asOf, closing.balance);
  let transfersPaired = 0;
  if (inserted > 0) ({ paired: transfersPaired } = await runTransferDetection(userId));

  return {
    transfersPaired,
    inserted,
    replaced,
    duplicates,
    rejected,
    skippedBeforeWatermark: startIdx,
    needsReview,
    processed: slice.length,
    parsed: rows.length,
  };
}

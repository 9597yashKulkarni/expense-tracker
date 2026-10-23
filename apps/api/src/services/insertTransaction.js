import { query } from '../db.js';
import { resolveCategory } from './categorize.js';
import { makeTransactionDedupeKey } from './dedupe.js';

/**
 * Insert one transaction with auto-category and dedupe.
 * @returns {'inserted'|'duplicate'|{ id: string }}
 */
export async function insertTransaction(userId, input) {
  let categoryId = input.categoryId ?? null;
  if (!categoryId) {
    categoryId = await resolveCategory(
      userId,
      {
        payee: input.payee,
        note: input.note,
        rawText: input.rawText,
      },
      input.direction ?? 'debit',
    );
  }
  const needsReview = !categoryId;
  const dedupeKey = makeTransactionDedupeKey(userId, input);

  try {
    const result = await query(
      `INSERT INTO transactions
         (user_id, account_id, category_id, booked_at, amount, direction,
          payee, note, source, dedupe_key, raw_text, needs_review)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
       RETURNING id`,
      [
        userId,
        input.accountId,
        categoryId,
        input.bookedAt,
        input.amount,
        input.direction,
        input.payee?.trim() || null,
        input.note?.trim() || null,
        input.source ?? 'manual',
        dedupeKey,
        input.rawText ?? null,
        needsReview,
      ],
    );
    return { status: 'inserted', id: result.rows[0].id, dedupeKey, categoryId };
  } catch (e) {
    if (e.code === '23505') return { status: 'duplicate', dedupeKey };
    throw e;
  }
}

import { query } from '../db.js';
import { noteCategorised, resolveCategoryDetailed } from './categorize.js';
import { merchantKey } from './merchant.js';
import { makeTransactionDedupeKey } from './dedupe.js';

/**
 * Insert one transaction with auto-category and dedupe.
 * @returns {'inserted'|'duplicate'|{ id: string }}
 */
export async function insertTransaction(userId, input) {
  let categoryId = input.categoryId ?? null;
  const key = merchantKey(input.payee, input.rawText);
  if (!categoryId) {
    ({ categoryId } = await resolveCategoryDetailed(
      userId,
      {
        payee: input.payee,
        note: input.note,
        rawText: input.rawText,
        merchantKey: key,
      },
      input.direction ?? 'debit',
      input.categorizeCtx ?? null,
    ));
  }
  const needsReview = !categoryId;
  const isPersonal = await shouldBePersonal(userId, input.accountId, key);
  const dedupeKey = makeTransactionDedupeKey(userId, input);

  try {
    const result = await query(
      `INSERT INTO transactions
         (user_id, account_id, category_id, booked_at, amount, direction,
          payee, note, source, dedupe_key, raw_text, needs_review, merchant_key, is_personal)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14)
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
        key,
        isPersonal,
      ],
    );
    noteCategorised(input.categorizeCtx, key, input.direction ?? 'debit', categoryId, input.bookedAt);
    return { status: 'inserted', id: result.rows[0].id, dedupeKey, categoryId };
  } catch (e) {
    if (e.code === '23505') return { status: 'duplicate', dedupeKey };
    throw e;
  }
}

/** New rows are personal when their account defaults to personal or the merchant is marked personal. */
async function shouldBePersonal(userId, accountId, key) {
  const r = await query(
    `SELECT (
       COALESCE((SELECT default_personal FROM financial_accounts WHERE id = $2 AND user_id = $1), false)
       OR ($3::text IS NOT NULL AND EXISTS (
            SELECT 1 FROM personal_merchants WHERE user_id = $1 AND merchant_key = $3))
     ) AS p`,
    [userId, accountId, key || null],
  );
  return r.rows[0].p === true;
}

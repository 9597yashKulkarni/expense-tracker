import { query } from '../db.js';

/**
 * Expense (debit) txns must use expense categories; credits use income categories.
 */
export async function assertCategoryMatchesDirection(userId, categoryId, direction) {
  if (!categoryId) return;
  const result = await query('SELECT kind, name FROM categories WHERE id = $1 AND user_id = $2', [
    categoryId,
    userId,
  ]);
  if (!result.rows.length) {
    throw Object.assign(new Error('Invalid category'), { status: 400 });
  }
  const { kind, name } = result.rows[0];
  if (direction === 'debit' && kind !== 'expense') {
    throw Object.assign(
      new Error(`“${name}” is an income category — use Transport, Food, etc. for spending.`),
      { status: 400 },
    );
  }
  if (direction === 'credit' && kind !== 'income') {
    throw Object.assign(
      new Error(`“${name}” is an expense category — use Salary or Other income for money received.`),
      { status: 400 },
    );
  }
}

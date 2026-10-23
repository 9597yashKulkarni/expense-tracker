import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { insertTransaction } from '../services/insertTransaction.js';
import { resolveCategory } from '../services/categorize.js';
import { assertCategoryMatchesDirection } from '../services/categoryValidation.js';
import { periodClause, resolvePeriod } from '../services/period.js';

const router = Router();

const createSchema = z.object({
  accountId: z.string().uuid(),
  categoryId: z.string().uuid().optional().nullable(),
  bookedAt: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  amount: z.number().positive(),
  direction: z.enum(['debit', 'credit']),
  payee: z.string().max(200).optional(),
  note: z.string().max(500).optional(),
  source: z.enum(['manual', 'paste', 'sms', 'email', 'statement', 'import']).optional(),
  rawText: z.string().max(4000).optional(),
});

const updateSchema = createSchema.partial().extend({
  categoryId: z.string().uuid().nullable().optional(),
});

router.get('/', requireAuth, async (req, res) => {
  const needsReview = req.query.needsReview === 'true';
  const period = resolvePeriod(req.query, { defaultKind: null });
  const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 200, 1), 500);
  const offset = Math.max(parseInt(req.query.offset, 10) || 0, 0);
  const params = [req.userId];
  let where = 't.user_id = $1';
  if (needsReview) where += ' AND t.needs_review = true';
  where += periodClause(period, 't.booked_at', params);
  const categoryId = req.query.categoryId;
  if (categoryId && /^[0-9a-f-]{36}$/i.test(String(categoryId))) {
    params.push(String(categoryId));
    where += ` AND t.category_id = $${params.length}`;
  }
  const total = await query(`SELECT COUNT(*)::int AS count FROM transactions t WHERE ${where}`, params);
  params.push(limit, offset);
  const result = await query(
    `SELECT t.id, t.account_id, t.category_id, t.booked_at, t.amount, t.direction,
            t.payee, t.note, t.source, t.needs_review, t.created_at,
            c.name AS category_name, c.icon AS category_icon,
            a.name AS account_name
     FROM transactions t
     LEFT JOIN categories c ON c.id = t.category_id
     JOIN financial_accounts a ON a.id = t.account_id
     WHERE ${where}
     ORDER BY t.booked_at DESC, t.created_at DESC, t.id
     LIMIT $${params.length - 1} OFFSET $${params.length}`,
    params,
  );
  res.set('X-Total-Count', String(total.rows[0].count));
  res.json(result.rows.map(mapTxn));
});

router.get('/review-count', requireAuth, async (req, res) => {
  const result = await query(
    'SELECT COUNT(*)::int AS count FROM transactions WHERE user_id = $1 AND needs_review = true',
    [req.userId],
  );
  res.json({ count: result.rows[0].count });
});

router.post('/', requireAuth, async (req, res) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  const acc = await query(
    'SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2',
    [d.accountId, req.userId],
  );
  if (!acc.rows.length) return res.status(400).json({ error: 'Invalid account' });
  if (d.categoryId) {
    try {
      await assertCategoryMatchesDirection(req.userId, d.categoryId, d.direction);
    } catch (e) {
      return res.status(e.status || 400).json({ error: e.message });
    }
  }
  const result = await insertTransaction(req.userId, d);
  if (result.status === 'duplicate') {
    return res.status(409).json({ error: 'Duplicate transaction' });
  }
  const row = await fetchTxn(req.userId, result.id);
  res.status(201).json(row);
});

router.patch('/:id', requireAuth, async (req, res) => {
  const parsed = updateSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  const existing = await query('SELECT * FROM transactions WHERE user_id = $1 AND id = $2', [
    req.userId,
    req.params.id,
  ]);
  if (!existing.rows.length) return res.status(404).json({ error: 'Not found' });
  const cur = existing.rows[0];

  const bookedAt = d.bookedAt ?? cur.booked_at.toISOString().slice(0, 10);
  const amount = d.amount ?? Number(cur.amount);
  const direction = d.direction ?? cur.direction;
  const payee = d.payee !== undefined ? d.payee?.trim() || null : cur.payee;
  const note = d.note !== undefined ? d.note?.trim() || null : cur.note;
  let categoryId = d.categoryId !== undefined ? d.categoryId : cur.category_id;
  if (d.categoryId === undefined && (d.payee || d.note)) {
    categoryId = await resolveCategory(req.userId, { payee, note, rawText: cur.raw_text }, direction);
  }
  if (categoryId) {
    try {
      await assertCategoryMatchesDirection(req.userId, categoryId, direction);
    } catch (e) {
      return res.status(e.status || 400).json({ error: e.message });
    }
  }
  const needsReview = !categoryId;

  await query(
    `UPDATE transactions SET
       account_id = COALESCE($3, account_id),
       category_id = $4,
       booked_at = COALESCE($5, booked_at),
       amount = COALESCE($6, amount),
       direction = COALESCE($7, direction),
       payee = $8,
       note = $9,
       needs_review = $10
     WHERE user_id = $1 AND id = $2`,
    [
      req.userId,
      req.params.id,
      d.accountId ?? null,
      categoryId,
      d.bookedAt ?? null,
      d.amount ?? null,
      d.direction ?? null,
      payee,
      note,
      needsReview,
    ],
  );
  res.json(await fetchTxn(req.userId, req.params.id));
});

router.delete('/:id', requireAuth, async (req, res) => {
  const result = await query('DELETE FROM transactions WHERE user_id = $1 AND id = $2 RETURNING id', [
    req.userId,
    req.params.id,
  ]);
  if (!result.rows.length) return res.status(404).json({ error: 'Not found' });
  res.json({ ok: true });
});

const categoryPatchSchema = z.object({
  categoryId: z.string().uuid().nullable(),
  createRule: z.boolean().optional(),
  matchValue: z.string().max(200).optional(),
});

router.patch('/:id/category', requireAuth, async (req, res) => {
  const parsed = categoryPatchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { categoryId, createRule, matchValue } = parsed.data;

  const existing = await query('SELECT payee FROM transactions WHERE user_id = $1 AND id = $2', [
    req.userId,
    req.params.id,
  ]);
  if (!existing.rows.length) return res.status(404).json({ error: 'Not found' });

  const txn = await query('SELECT direction FROM transactions WHERE user_id = $1 AND id = $2', [
    req.userId,
    req.params.id,
  ]);
  if (categoryId) {
    try {
      await assertCategoryMatchesDirection(req.userId, categoryId, txn.rows[0].direction);
    } catch (e) {
      return res.status(e.status || 400).json({ error: e.message });
    }
  }

  await query(
    `UPDATE transactions SET category_id = $3, needs_review = $4
     WHERE user_id = $1 AND id = $2`,
    [req.userId, req.params.id, categoryId, !categoryId],
  );

  if (createRule && categoryId) {
    const needle = (matchValue || existing.rows[0].payee || '').trim();
    if (needle.length >= 2) {
      await query(
        `INSERT INTO category_rules (user_id, match_type, match_value, category_id, priority)
         VALUES ($1, 'payee_contains', $2, $3, 10)`,
        [req.userId, needle, categoryId],
      );
    }
  }

  res.json(await fetchTxn(req.userId, req.params.id));
});

async function fetchTxn(userId, id) {
  const result = await query(
    `SELECT t.id, t.account_id, t.category_id, t.booked_at, t.amount, t.direction,
            t.payee, t.note, t.source, t.needs_review, t.created_at,
            c.name AS category_name, c.icon AS category_icon,
            a.name AS account_name
     FROM transactions t
     LEFT JOIN categories c ON c.id = t.category_id
     JOIN financial_accounts a ON a.id = t.account_id
     WHERE t.user_id = $1 AND t.id = $2`,
    [userId, id],
  );
  return mapTxn(result.rows[0]);
}

function mapTxn(row) {
  const needsReview = row.needs_review;
  return {
    id: row.id,
    accountId: row.account_id,
    accountName: row.account_name,
    categoryId: row.category_id,
    categoryName: row.category_name,
    categoryIcon: row.category_icon,
    bookedAt: row.booked_at,
    amount: Number(row.amount),
    direction: row.direction,
    payee: row.payee,
    note: row.note,
    source: row.source,
    needsReview,
    reviewReason: needsReview
      ? 'Imported without a budget category — pick one so spend charts and budgets stay accurate.'
      : null,
    createdAt: row.created_at,
  };
}

export default router;

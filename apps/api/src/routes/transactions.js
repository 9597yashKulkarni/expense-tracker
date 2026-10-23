import { Router } from 'express';
import { z } from 'zod';
import { createHash } from 'crypto';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';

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

router.get('/', requireAuth, async (req, res) => {
  const month = req.query.month;
  let sql = `
    SELECT t.id, t.account_id, t.category_id, t.booked_at, t.amount, t.direction,
           t.payee, t.note, t.source, t.created_at,
           c.name AS category_name, c.icon AS category_icon,
           a.name AS account_name
    FROM transactions t
    LEFT JOIN categories c ON c.id = t.category_id
    JOIN financial_accounts a ON a.id = t.account_id
    WHERE t.user_id = $1`;
  const params = [req.userId];
  if (month && /^\d{4}-\d{2}$/.test(String(month))) {
    sql += ` AND t.booked_at >= $2::date AND t.booked_at < ($2::date + interval '1 month')`;
    params.push(`${month}-01`);
  }
  sql += ' ORDER BY t.booked_at DESC, t.created_at DESC LIMIT 500';
  const result = await query(sql, params);
  res.json(result.rows.map(mapTxn));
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
  const dedupeKey = makeDedupeKey(req.userId, d);
  try {
    const result = await query(
      `INSERT INTO transactions
         (user_id, account_id, category_id, booked_at, amount, direction,
          payee, note, source, dedupe_key, raw_text)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
       RETURNING id, account_id, category_id, booked_at, amount, direction,
                 payee, note, source, created_at`,
      [
        req.userId,
        d.accountId,
        d.categoryId ?? null,
        d.bookedAt,
        d.amount,
        d.direction,
        d.payee?.trim() || null,
        d.note?.trim() || null,
        d.source ?? 'manual',
        dedupeKey,
        d.rawText ?? null,
      ],
    );
    res.status(201).json(mapTxn(result.rows[0]));
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'Duplicate transaction' });
    throw e;
  }
});

router.patch('/:id/category', requireAuth, async (req, res) => {
  const categoryId = z.string().uuid().nullable().parse(req.body.categoryId);
  const result = await query(
    `UPDATE transactions SET category_id = $3
     WHERE user_id = $1 AND id = $2
     RETURNING id, account_id, category_id, booked_at, amount, direction,
               payee, note, source, created_at`,
    [req.userId, req.params.id, categoryId],
  );
  if (!result.rows.length) return res.status(404).json({ error: 'Not found' });
  res.json(mapTxn(result.rows[0]));
});

function makeDedupeKey(userId, d) {
  const raw = `${userId}|${d.accountId}|${d.bookedAt}|${d.amount}|${d.direction}|${d.payee || ''}`;
  return createHash('sha256').update(raw).digest('hex').slice(0, 32);
}

function mapTxn(row) {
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
    createdAt: row.created_at,
  };
}

export default router;

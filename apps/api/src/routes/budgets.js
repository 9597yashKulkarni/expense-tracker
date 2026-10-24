import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';

const router = Router();

router.get('/', requireAuth, async (req, res) => {
  const month = req.query.month;
  if (!month || !/^\d{4}-\d{2}$/.test(String(month))) {
    return res.status(400).json({ error: 'Query month=YYYY-MM required' });
  }
  const monthStart = `${month}-01`;
  const result = await query(
    `SELECT b.id, b.category_id, b.month_year, b.limit_amount,
            c.name AS category_name, c.icon AS category_icon,
            COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount ELSE 0 END), 0) AS spent
     FROM budgets b
     JOIN categories c ON c.id = b.category_id
     LEFT JOIN transactions t ON t.category_id = b.category_id
       AND t.user_id = b.user_id
       AND NOT t.is_transfer
       AND t.booked_at >= b.month_year
       AND t.booked_at < (b.month_year + interval '1 month')
     WHERE b.user_id = $1 AND b.month_year = $2::date
     GROUP BY b.id, c.name, c.icon
     ORDER BY c.name`,
    [req.userId, monthStart],
  );
  res.json(
    result.rows.map((row) => {
      const limit = Number(row.limit_amount);
      const spent = Number(row.spent);
      const ratio = limit > 0 ? spent / limit : 0;
      let alert = null;
      if (ratio >= 1) alert = 'over';
      else if (ratio >= 0.8) alert = 'warning';
      return {
        id: row.id,
        categoryId: row.category_id,
        categoryName: row.category_name,
        categoryIcon: row.category_icon,
        month: month,
        limitAmount: limit,
        spent,
        remaining: Math.max(0, limit - spent),
        percentUsed: Math.round(ratio * 100),
        alert,
      };
    }),
  );
});

const upsertSchema = z.object({
  categoryId: z.string().uuid(),
  month: z.string().regex(/^\d{4}-\d{2}$/),
  limitAmount: z.number().positive(),
});

router.put('/', requireAuth, async (req, res) => {
  const parsed = upsertSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { categoryId, month, limitAmount } = parsed.data;
  const cat = await query(
    'SELECT id FROM categories WHERE id = $1 AND user_id = $2',
    [categoryId, req.userId],
  );
  if (!cat.rows.length) return res.status(400).json({ error: 'Invalid category' });
  await query(
    `INSERT INTO budgets (user_id, category_id, month_year, limit_amount)
     VALUES ($1, $2, $3::date, $4)
     ON CONFLICT (user_id, category_id, month_year)
     DO UPDATE SET limit_amount = EXCLUDED.limit_amount`,
    [req.userId, categoryId, `${month}-01`, limitAmount],
  );
  res.json({ ok: true });
});

export default router;

import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { createCategorizeContext, resolveCategoryDetailed } from '../services/categorize.js';

const router = Router();

router.get('/', requireAuth, async (req, res) => {
  const result = await query(
    `SELECT r.id, r.match_type, r.match_value, r.priority, r.category_id,
            c.name AS category_name, c.icon AS category_icon
     FROM category_rules r
     JOIN categories c ON c.id = r.category_id
     WHERE r.user_id = $1
     ORDER BY r.priority DESC, r.created_at ASC`,
    [req.userId],
  );
  res.json(
    result.rows.map((row) => ({
      id: row.id,
      matchType: row.match_type,
      matchValue: row.match_value,
      priority: row.priority,
      categoryId: row.category_id,
      categoryName: row.category_name,
      categoryIcon: row.category_icon,
    })),
  );
});

const createSchema = z.object({
  matchType: z.enum(['payee_contains', 'note_contains', 'raw_contains']),
  matchValue: z.string().min(1).max(200),
  categoryId: z.string().uuid(),
  priority: z.number().int().min(0).max(1000).optional(),
});

router.post('/', requireAuth, async (req, res) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  const cat = await query('SELECT id FROM categories WHERE id = $1 AND user_id = $2', [
    d.categoryId,
    req.userId,
  ]);
  if (!cat.rows.length) return res.status(400).json({ error: 'Invalid category' });
  const result = await query(
    `INSERT INTO category_rules (user_id, match_type, match_value, category_id, priority)
     VALUES ($1, $2, $3, $4, $5)
     RETURNING id, match_type, match_value, priority, category_id`,
    [req.userId, d.matchType, d.matchValue.trim(), d.categoryId, d.priority ?? 0],
  );
  const row = result.rows[0];
  res.status(201).json({
    id: row.id,
    matchType: row.match_type,
    matchValue: row.match_value,
    priority: row.priority,
    categoryId: row.category_id,
  });
});

router.post('/apply-all', requireAuth, async (req, res) => {
  const onlyUncategorized = req.body.onlyUncategorized !== false;
  const result = await query(
    `SELECT id, category_id, direction, payee, note, raw_text
     FROM transactions
     WHERE user_id = $1
     ${onlyUncategorized ? 'AND (category_id IS NULL OR needs_review = true)' : ''}`,
    [req.userId],
  );
  let updated = 0;
  let unchanged = 0;
  const bySource = { rule: 0, history: 0, heuristic: 0 };
  const ctx = createCategorizeContext(req.userId, { bulk: true });
  for (const t of result.rows) {
    const { categoryId, source } = await resolveCategoryDetailed(
      req.userId,
      {
        payee: t.payee,
        note: t.note,
        rawText: t.raw_text,
      },
      t.direction,
      ctx,
    );
    if (!categoryId) {
      unchanged += 1;
      continue;
    }
    if (t.category_id === categoryId) {
      unchanged += 1;
      await query(
        'UPDATE transactions SET needs_review = false WHERE id = $1 AND user_id = $2',
        [t.id, req.userId],
      );
      continue;
    }
    await query(
      `UPDATE transactions SET category_id = $3, needs_review = false
       WHERE id = $1 AND user_id = $2`,
      [t.id, req.userId, categoryId],
    );
    updated += 1;
    bySource[source] += 1;
  }
  res.json({ scanned: result.rows.length, updated, unchanged, bySource });
});

router.delete('/:id', requireAuth, async (req, res) => {
  const result = await query('DELETE FROM category_rules WHERE user_id = $1 AND id = $2 RETURNING id', [
    req.userId,
    req.params.id,
  ]);
  if (!result.rows.length) return res.status(404).json({ error: 'Not found' });
  res.json({ ok: true });
});

export default router;

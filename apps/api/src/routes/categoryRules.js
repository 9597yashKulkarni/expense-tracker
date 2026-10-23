import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';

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

router.delete('/:id', requireAuth, async (req, res) => {
  const result = await query('DELETE FROM category_rules WHERE user_id = $1 AND id = $2 RETURNING id', [
    req.userId,
    req.params.id,
  ]);
  if (!result.rows.length) return res.status(404).json({ error: 'Not found' });
  res.json({ ok: true });
});

export default router;

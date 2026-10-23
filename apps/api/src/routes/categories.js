import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';

const router = Router();

router.get('/', requireAuth, async (req, res) => {
  const result = await query(
    `SELECT id, slug, name, kind, icon, is_system
     FROM categories WHERE user_id = $1
     ORDER BY kind, name`,
    [req.userId],
  );
  res.json(result.rows.map(mapCategory));
});

const createSchema = z.object({
  name: z.string().min(1).max(80),
  slug: z.string().min(1).max(80).regex(/^[a-z0-9-]+$/),
  kind: z.enum(['expense', 'income']),
  icon: z.string().max(8).optional(),
});

router.post('/', requireAuth, async (req, res) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { name, slug, kind, icon } = parsed.data;
  try {
    const result = await query(
      `INSERT INTO categories (user_id, slug, name, kind, icon, is_system)
       VALUES ($1, $2, $3, $4, $5, false)
       RETURNING id, slug, name, kind, icon, is_system`,
      [req.userId, slug, name, kind, icon ?? null],
    );
    res.status(201).json(mapCategory(result.rows[0]));
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'Slug already exists' });
    throw e;
  }
});

function mapCategory(row) {
  return {
    id: row.id,
    slug: row.slug,
    name: row.name,
    kind: row.kind,
    icon: row.icon,
    isSystem: row.is_system,
  };
}

export default router;

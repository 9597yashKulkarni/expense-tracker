import { Router } from 'express';
import { z } from 'zod';
import { pool, query } from '../db.js';
import { ensureSystemCategories } from '../defaultCategories.js';
import { requireAuth } from '../middleware/auth.js';

const router = Router();

/** Pure: lowercase hyphenated slug from a display name. */
export function slugify(name) {
  const base = String(name)
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 60)
    .replace(/-+$/g, '');
  return base || 'category';
}

/** Pure: first free slug (`base`, `base-2`, `base-3`...) given the slugs already used. */
export function uniqueSlug(base, taken) {
  const used = taken instanceof Set ? taken : new Set(taken);
  if (!used.has(base)) return base;
  for (let i = 2; ; i += 1) {
    const candidate = `${base}-${i}`;
    if (!used.has(candidate)) return candidate;
  }
}

router.get('/', requireAuth, async (req, res) => {
  await ensureSystemCategories(query, req.userId);
  const result = await query(
    `SELECT c.id, c.slug, c.name, c.kind, c.icon, c.is_system,
            (SELECT COUNT(*)::int FROM transactions t WHERE t.category_id = c.id AND t.user_id = c.user_id) AS txn_count
     FROM categories c WHERE c.user_id = $1
     ORDER BY c.kind, c.name`,
    [req.userId],
  );
  res.json(result.rows.map(mapCategory));
});

const keywordsSchema = z
  .array(z.string().trim().min(2).max(60))
  .max(20)
  .optional();

const createSchema = z.object({
  name: z.string().trim().min(1).max(60),
  slug: z.string().min(1).max(80).regex(/^[a-z0-9-]+$/).optional(),
  kind: z.enum(['expense', 'income']),
  icon: z.string().max(16).optional(),
  keywords: keywordsSchema,
});

const patchSchema = z.object({
  name: z.string().trim().min(1).max(60).optional(),
  icon: z.string().max(16).nullable().optional(),
});

async function nameTaken(userId, kind, name, exceptId = null) {
  const r = await query(
    'SELECT id FROM categories WHERE user_id = $1 AND kind = $2 AND lower(name) = lower($3) AND ($4::uuid IS NULL OR id <> $4::uuid)',
    [userId, kind, name, exceptId],
  );
  return r.rows.length > 0;
}

const DUP_MESSAGE = (name, kind) => `You already have a ${kind} category named “${name}”.`;

router.post('/', requireAuth, async (req, res) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { name, kind, icon } = parsed.data;
  await ensureSystemCategories(query, req.userId);
  if (await nameTaken(req.userId, kind, name)) {
    return res.status(409).json({ error: DUP_MESSAGE(name, kind) });
  }

  const keywords = [];
  const seen = new Set();
  for (const k of parsed.data.keywords ?? []) {
    const low = k.toLowerCase();
    if (!seen.has(low)) {
      seen.add(low);
      keywords.push(k);
    }
  }

  const client = await pool.connect();
  try {
    let row = null;
    for (let attempt = 0; attempt < 5 && !row; attempt += 1) {
      const taken = await client.query('SELECT slug FROM categories WHERE user_id = $1', [req.userId]);
      const slug = parsed.data.slug
        ? parsed.data.slug
        : uniqueSlug(slugify(name), new Set(taken.rows.map((r) => r.slug)));
      try {
        const ins = await client.query(
          `INSERT INTO categories (user_id, slug, name, kind, icon, is_system)
           VALUES ($1, $2, $3, $4, $5, false)
           RETURNING id, slug, name, kind, icon, is_system`,
          [req.userId, slug, name, kind, icon ?? null],
        );
        row = ins.rows[0];
      } catch (e) {
        if (e.code !== '23505') throw e;
        if (parsed.data.slug) return res.status(409).json({ error: 'Slug already exists' });
        if (await nameTaken(req.userId, kind, name)) {
          return res.status(409).json({ error: DUP_MESSAGE(name, kind) });
        }
      }
    }
    if (!row) return res.status(409).json({ error: 'Could not allocate a unique slug, please retry' });

    let retaggedCount = 0;
    if (keywords.length) {
      await client.query(
        `INSERT INTO category_rules (user_id, match_type, match_value, category_id, priority)
         SELECT $1, 'payee_contains', k, $2, 5 FROM unnest($3::text[]) AS k`,
        [req.userId, row.id, keywords],
      );
      const direction = kind === 'income' ? 'credit' : 'debit';
      const upd = await client.query(
        `UPDATE transactions t SET category_id = $2, needs_review = false
          WHERE t.user_id = $1 AND t.category_id IS NULL AND t.direction = $3
            AND t.payee IS NOT NULL
            AND EXISTS (SELECT 1 FROM unnest($4::text[]) AS k WHERE position(lower(k) in lower(t.payee)) > 0)`,
        [req.userId, row.id, direction, keywords],
      );
      retaggedCount = upd.rowCount;
    }
    res.status(201).json({
      ...mapCategory(row),
      isSystem: false,
      rulesCreated: keywords.length,
      retaggedCount,
    });
  } finally {
    client.release();
  }
});

router.patch('/:id', requireAuth, async (req, res) => {
  if (!/^[0-9a-f-]{36}$/i.test(req.params.id)) return res.status(404).json({ error: 'Not found' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const cur = await query('SELECT id, kind FROM categories WHERE id = $1 AND user_id = $2', [req.params.id, req.userId]);
  if (!cur.rows.length) return res.status(404).json({ error: 'Not found' });
  const { name, icon } = parsed.data;
  if (name !== undefined && (await nameTaken(req.userId, cur.rows[0].kind, name, req.params.id))) {
    return res.status(409).json({ error: DUP_MESSAGE(name, cur.rows[0].kind) });
  }
  try {
    const result = await query(
      `UPDATE categories SET name = COALESCE($3, name), icon = CASE WHEN $4::boolean THEN $5 ELSE icon END
       WHERE id = $1 AND user_id = $2
       RETURNING id, slug, name, kind, icon, is_system,
         (SELECT COUNT(*)::int FROM transactions t WHERE t.category_id = categories.id AND t.user_id = categories.user_id) AS txn_count`,
      [req.params.id, req.userId, name ?? null, icon !== undefined, icon ?? null],
    );
    res.json(mapCategory(result.rows[0]));
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: DUP_MESSAGE(name, cur.rows[0].kind) });
    throw e;
  }
});

router.delete('/:id', requireAuth, async (req, res) => {
  if (!/^[0-9a-f-]{36}$/i.test(req.params.id)) return res.status(404).json({ error: 'Not found' });
  const cur = await query('SELECT id, kind, is_system FROM categories WHERE id = $1 AND user_id = $2', [
    req.params.id,
    req.userId,
  ]);
  if (!cur.rows.length) return res.status(404).json({ error: 'Not found' });
  const cat = cur.rows[0];
  if (cat.is_system) return res.status(409).json({ error: 'Built-in categories cannot be deleted' });

  const reassignTo = req.query.reassignTo && req.query.reassignTo !== 'none' ? String(req.query.reassignTo) : null;
  if (reassignTo) {
    const ok =
      /^[0-9a-f-]{36}$/i.test(reassignTo) && reassignTo !== cat.id
        ? await query('SELECT id FROM categories WHERE id = $1 AND user_id = $2 AND kind = $3', [reassignTo, req.userId, cat.kind])
        : { rows: [] };
    if (!ok.rows.length) {
      return res.status(400).json({ error: 'reassignTo must be another category of the same kind (expense/income)' });
    }
  }

  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    let reassigned = 0;
    let unassigned = 0;
    if (reassignTo) {
      const r = await client.query(
        'UPDATE transactions SET category_id = $3, needs_review = false WHERE user_id = $1 AND category_id = $2',
        [req.userId, cat.id, reassignTo],
      );
      reassigned = r.rowCount;
    } else {
      const r = await client.query(
        'UPDATE transactions SET category_id = NULL, needs_review = true WHERE user_id = $1 AND category_id = $2',
        [req.userId, cat.id],
      );
      unassigned = r.rowCount;
    }
    await client.query('DELETE FROM category_rules WHERE user_id = $1 AND category_id = $2', [req.userId, cat.id]);
    await client.query('DELETE FROM categories WHERE id = $1 AND user_id = $2', [cat.id, req.userId]);
    await client.query('COMMIT');
    res.json({ deleted: true, reassigned, unassigned });
  } catch (e) {
    await client.query('ROLLBACK');
    throw e;
  } finally {
    client.release();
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
    ...(row.txn_count !== undefined ? { txnCount: row.txn_count } : {}),
  };
}

export default router;

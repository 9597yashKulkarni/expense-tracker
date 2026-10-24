import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { runReparse } from '../services/reparse.js';

const router = Router();

const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

const bodySchema = z.object({
  accountId: z.string().uuid().optional(),
  from: day.optional(),
  to: day.optional(),
  dryRun: z.boolean().optional().default(true),
  includePayee: z.boolean().optional().default(true),
});

/**
 * POST /imports/reparse
 * Rebuild amount / direction / payee (and date) of rows imported earlier from their stored raw text,
 * using the current parsers. dryRun (default true) only previews; dryRun=false applies the changes in
 * one transaction. Manual rows are never touched.
 */
router.post('/', requireAuth, async (req, res) => {
  const parsed = bodySchema.safeParse(req.body ?? {});
  if (!parsed.success) {
    return res.status(400).json({ error: 'Invalid re-check request', details: parsed.error.flatten() });
  }
  const { accountId, from, to, dryRun, includePayee } = parsed.data;
  if (from && to && from > to) {
    return res.status(400).json({ error: '"from" must not be after "to"' });
  }
  if (accountId) {
    const acc = await query('SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2', [
      accountId,
      req.userId,
    ]);
    if (!acc.rows.length) return res.status(400).json({ error: 'Invalid account' });
  }
  try {
    const result = await runReparse({ userId: req.userId, accountId, from, to, dryRun, includePayee });
    res.json(result);
  } catch (e) {
    console.error(e);
    res.status(e.status || 500).json({ error: e.message || 'Re-check failed' });
  }
});

export default router;

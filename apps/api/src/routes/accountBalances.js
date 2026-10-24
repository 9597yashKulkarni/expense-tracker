import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { listBalances, recordManualBalance } from '../services/balances.js';

const router = Router();

async function owns(userId, id) {
  if (!z.string().uuid().safeParse(id).success) return false;
  const r = await query('SELECT 1 FROM financial_accounts WHERE id = $1 AND user_id = $2', [id, userId]);
  return r.rows.length > 0;
}

router.get('/:id/balances', requireAuth, async (req, res, next) => {
  if (!(await owns(req.userId, req.params.id))) return next();
  res.json(await listBalances(req.userId, req.params.id));
});

const schema = z.object({
  asOf: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  balance: z.number().min(-9999999999999).max(9999999999999),
});

router.post('/:id/balances', requireAuth, async (req, res, next) => {
  if (!(await owns(req.userId, req.params.id))) return res.status(404).json({ error: 'Account not found' });
  const parsed = schema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  await recordManualBalance(req.userId, req.params.id, parsed.data.asOf, parsed.data.balance);
  res.status(201).json({ ok: true, ...parsed.data, source: 'manual' });
});

export default router;

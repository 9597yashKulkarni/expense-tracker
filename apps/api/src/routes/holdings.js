import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';

const router = Router();

router.get('/', requireAuth, async (req, res) => {
  const result = await query(
    `SELECT h.id, h.account_id, h.name, h.symbol_or_isin, h.quantity,
            h.unit_price_inr, h.as_of_date, a.name AS account_name
     FROM holdings h
     JOIN financial_accounts a ON a.id = h.account_id
     WHERE h.user_id = $1
     ORDER BY a.name, h.name`,
    [req.userId],
  );
  res.json(
    result.rows.map((row) => ({
      id: row.id,
      accountId: row.account_id,
      accountName: row.account_name,
      name: row.name,
      symbolOrIsin: row.symbol_or_isin,
      quantity: Number(row.quantity),
      unitPriceInr: row.unit_price_inr != null ? Number(row.unit_price_inr) : null,
      valueInr:
        row.unit_price_inr != null
          ? Number(row.quantity) * Number(row.unit_price_inr)
          : null,
      asOfDate: row.as_of_date,
    })),
  );
});

const createSchema = z.object({
  accountId: z.string().uuid(),
  name: z.string().min(1).max(200),
  symbolOrIsin: z.string().max(32).optional(),
  quantity: z.number().nonnegative(),
  unitPriceInr: z.number().nonnegative().optional(),
  asOfDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
});

router.post('/', requireAuth, async (req, res) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  const acc = await query(
    `SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2`,
    [d.accountId, req.userId],
  );
  if (!acc.rows.length) return res.status(400).json({ error: 'Invalid account' });
  const result = await query(
    `INSERT INTO holdings (user_id, account_id, name, symbol_or_isin, quantity, unit_price_inr, as_of_date)
     VALUES ($1, $2, $3, $4, $5, $6, $7)
     RETURNING id, account_id, name, symbol_or_isin, quantity, unit_price_inr, as_of_date`,
    [
      req.userId,
      d.accountId,
      d.name.trim(),
      d.symbolOrIsin?.trim() || null,
      d.quantity,
      d.unitPriceInr ?? null,
      d.asOfDate ?? null,
    ],
  );
  const row = result.rows[0];
  res.status(201).json({
    id: row.id,
    accountId: row.account_id,
    name: row.name,
    symbolOrIsin: row.symbol_or_isin,
    quantity: Number(row.quantity),
    unitPriceInr: row.unit_price_inr != null ? Number(row.unit_price_inr) : null,
    asOfDate: row.as_of_date,
  });
});

const snapshotSchema = z.object({
  accountId: z.string().uuid(),
  asOfDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  balanceInr: z.number(),
});

router.post('/snapshots', requireAuth, async (req, res) => {
  const parsed = snapshotSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  const owned = await query('SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2', [
    d.accountId,
    req.userId,
  ]);
  if (!owned.rows.length) return res.status(400).json({ error: 'Invalid account' });
  await query(
    `INSERT INTO balance_snapshots (user_id, account_id, as_of_date, balance_inr)
     VALUES ($1, $2, $3, $4)
     ON CONFLICT (account_id, as_of_date) DO UPDATE SET balance_inr = EXCLUDED.balance_inr`,
    [req.userId, d.accountId, d.asOfDate, d.balanceInr],
  );
  res.json({ ok: true });
});

export default router;

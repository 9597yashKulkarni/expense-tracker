import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { effectiveHoldingType, isIsin, istToday } from '../services/investments/common.js';

const router = Router();

const HOLDING_COLUMNS = `h.id, h.account_id, h.name, h.symbol_or_isin, h.quantity,
  h.unit_price_inr, to_char(h.as_of_date, 'YYYY-MM-DD') AS as_of_date,
  h.holding_type, h.isin, h.cost_value_inr, h.amc_or_broker, h.folio_or_client_id,
  h.price_source, to_char(h.price_as_of, 'YYYY-MM-DD') AS price_as_of, h.source, h.updated_at`;

export function mapHolding(row) {
  const quantity = Number(row.quantity);
  const price = row.unit_price_inr != null ? Number(row.unit_price_inr) : null;
  const value = price != null ? quantity * price : null;
  const cost = row.cost_value_inr != null ? Number(row.cost_value_inr) : null;
  const gain = value != null && cost != null ? value - cost : null;
  return {
    id: row.id,
    accountId: row.account_id,
    accountName: row.account_name,
    name: row.name,
    symbolOrIsin: row.symbol_or_isin,
    quantity,
    unitPriceInr: price,
    valueInr: value,
    asOfDate: row.as_of_date,
    holdingType: effectiveHoldingType(row),
    isin: row.isin ?? (isIsin(row.symbol_or_isin) ? row.symbol_or_isin : null),
    costValueInr: cost,
    gainInr: gain,
    gainPct: gain != null && cost > 0 ? (gain / cost) * 100 : null,
    amcOrBroker: row.amc_or_broker,
    folioOrClientId: row.folio_or_client_id,
    priceSource: row.price_source,
    priceAsOf: row.price_as_of,
    source: row.source,
    updatedAt: row.updated_at,
  };
}

router.get('/', requireAuth, async (req, res) => {
  const result = await query(
    `SELECT ${HOLDING_COLUMNS}, a.name AS account_name
     FROM holdings h
     JOIN financial_accounts a ON a.id = h.account_id
     WHERE h.user_id = $1
     ORDER BY a.name, h.name`,
    [req.userId],
  );
  res.json(result.rows.map(mapHolding));
});

const dateString = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const holdingTypes = ['mutual_fund', 'stock', 'etf', 'bond', 'other'];

const createSchema = z.object({
  accountId: z.string().uuid(),
  name: z.string().min(1).max(200),
  symbolOrIsin: z.string().max(32).optional(),
  quantity: z.number().nonnegative(),
  unitPriceInr: z.number().nonnegative().optional(),
  asOfDate: dateString.optional(),
  holdingType: z.enum(holdingTypes).optional(),
  costValueInr: z.number().nonnegative().optional(),
  folioOrClientId: z.string().max(60).optional(),
  amcOrBroker: z.string().max(120).optional(),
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
  const symbolOrIsin = d.symbolOrIsin?.trim() || null;
  const isin = symbolOrIsin && isIsin(symbolOrIsin) ? symbolOrIsin.toUpperCase() : null;
  const result = await query(
    `INSERT INTO holdings
       (user_id, account_id, name, symbol_or_isin, quantity, unit_price_inr, as_of_date,
        holding_type, isin, cost_value_inr, amc_or_broker, folio_or_client_id,
        price_source, price_as_of, source)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, 'manual')
     RETURNING id`,
    [
      req.userId,
      d.accountId,
      d.name.trim(),
      symbolOrIsin,
      d.quantity,
      d.unitPriceInr ?? null,
      d.asOfDate ?? null,
      d.holdingType ?? null,
      isin,
      d.costValueInr ?? null,
      d.amcOrBroker?.trim() || null,
      d.folioOrClientId?.trim() || null,
      d.unitPriceInr != null ? 'manual' : null,
      d.unitPriceInr != null ? d.asOfDate ?? istToday() : null,
    ],
  );
  const created = await fetchOne(req.userId, result.rows[0].id);
  res.status(201).json(created);
});

const patchSchema = z
  .object({
    name: z.string().min(1).max(200),
    quantity: z.number().nonnegative(),
    unitPriceInr: z.number().nonnegative().nullable(),
    costValueInr: z.number().nonnegative().nullable(),
    holdingType: z.enum(holdingTypes).nullable(),
    asOfDate: dateString,
  })
  .partial();

router.patch('/:id', requireAuth, async (req, res) => {
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  const existing = await query(
    'SELECT id, name, import_key, isin, folio_or_client_id, holding_type FROM holdings WHERE id = $1 AND user_id = $2',
    [req.params.id, req.userId],
  );
  if (!existing.rows.length) return res.status(404).json({ error: 'Holding not found' });
  const fields = [];
  const values = [req.userId, req.params.id];
  const set = (column, value) => {
    values.push(value);
    fields.push(`${column} = $${values.length}`);
  };
  if (d.name !== undefined) set('name', d.name.trim());
  if (d.quantity !== undefined) set('quantity', d.quantity);
  if (d.unitPriceInr !== undefined) {
    set('unit_price_inr', d.unitPriceInr);
    set('price_source', d.unitPriceInr == null ? null : 'manual');
    set('price_as_of', d.unitPriceInr == null ? null : istToday());
  }
  if (d.costValueInr !== undefined) set('cost_value_inr', d.costValueInr);
  if (d.holdingType !== undefined) set('holding_type', d.holdingType);
  if (d.asOfDate !== undefined) set('as_of_date', d.asOfDate);
  if (!fields.length) return res.status(400).json({ error: 'No fields to update' });
  fields.push('updated_at = now()');
  await query(`UPDATE holdings SET ${fields.join(', ')} WHERE user_id = $1 AND id = $2`, values);
  res.json(await fetchOne(req.userId, req.params.id));
});

router.delete('/:id', requireAuth, async (req, res) => {
  const result = await query('DELETE FROM holdings WHERE id = $1 AND user_id = $2', [
    req.params.id,
    req.userId,
  ]);
  if (!result.rowCount) return res.status(404).json({ error: 'Holding not found' });
  res.json({ ok: true });
});

async function fetchOne(userId, id) {
  const result = await query(
    `SELECT ${HOLDING_COLUMNS}, a.name AS account_name
     FROM holdings h JOIN financial_accounts a ON a.id = h.account_id
     WHERE h.user_id = $1 AND h.id = $2`,
    [userId, id],
  );
  return mapHolding(result.rows[0]);
}

const snapshotSchema = z.object({
  accountId: z.string().uuid(),
  asOfDate: dateString,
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

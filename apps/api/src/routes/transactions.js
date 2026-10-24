import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { insertTransaction } from '../services/insertTransaction.js';
import { createCategorizeContext, resolveCategory, resolveCategoryDetailed } from '../services/categorize.js';
import { isUsableMerchantKey, merchantKey, merchantLabel } from '../services/merchant.js';
import { assertCategoryMatchesDirection } from '../services/categoryValidation.js';
import { periodClause, resolvePeriod } from '../services/period.js';
import { getTransferSuggestions, householdIdOf, loadNameHints, matchNameHint, pairMerchantGroup, runTransferDetection } from '../services/transfers.js';
import { sharedAccountsSql } from '../services/householdCore.js';

/** Lateral join giving the linked partner row (own, or in a household-shared account and not personal). */
const partnerJoin = (hParam) => `LEFT JOIN LATERAL (
  SELECT pa.name AS account_name, p.booked_at, pu.display_name AS owner_name, p.user_id
  FROM transactions p
  JOIN financial_accounts pa ON pa.id = p.account_id
  JOIN users pu ON pu.id = p.user_id
  WHERE t.transfer_pair_id IS NOT NULL AND p.transfer_pair_id = t.transfer_pair_id AND p.id <> t.id
    AND (p.user_id = t.user_id OR (p.is_personal = false AND p.account_id IN (${sharedAccountsSql(hParam)})))
  LIMIT 1) tp ON true`;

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

const updateSchema = createSchema.partial().extend({
  categoryId: z.string().uuid().nullable().optional(),
});

router.get('/', requireAuth, async (req, res) => {
  const needsReview = req.query.needsReview === 'true';
  const period = resolvePeriod(req.query, { defaultKind: null });
  const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 200, 1), 500);
  const offset = Math.max(parseInt(req.query.offset, 10) || 0, 0);
  const params = [req.userId];
  let where = 't.user_id = $1';
  if (needsReview) where += ' AND t.needs_review = true';
  where += periodClause(period, 't.booked_at', params);
  const categoryId = req.query.categoryId;
  if (categoryId && /^[0-9a-f-]{36}$/i.test(String(categoryId))) {
    params.push(String(categoryId));
    where += ` AND t.category_id = $${params.length}`;
  }
  const accountId = req.query.accountId;
  if (accountId && /^[0-9a-f-]{36}$/i.test(String(accountId))) {
    params.push(String(accountId));
    where += ` AND t.account_id = $${params.length}`;
  }
  if (req.query.isTransfer === 'true') where += ' AND t.is_transfer = true';
  else if (req.query.isTransfer === 'false') where += ' AND t.is_transfer = false';
  const total = await query(`SELECT COUNT(*)::int AS count FROM transactions t WHERE ${where}`, params);
  const hid = await householdIdOf(req.userId);
  params.push(hid);
  const hParam = `$${params.length}`;
  params.push(limit, offset);
  const result = await query(
    `SELECT t.id, t.user_id, t.account_id, t.category_id, t.booked_at, t.amount, t.direction,
            t.payee, t.note, t.source, t.needs_review, t.created_at,
            t.is_transfer, t.transfer_pair_id, t.transfer_source, t.is_personal,
            c.name AS category_name, c.icon AS category_icon,
            a.name AS account_name,
            tp.account_name AS partner_account, tp.booked_at AS partner_booked_at, tp.owner_name AS partner_owner, tp.user_id AS partner_user_id
     FROM transactions t
     LEFT JOIN categories c ON c.id = t.category_id
     JOIN financial_accounts a ON a.id = t.account_id
     ${partnerJoin(hParam)}
     WHERE ${where}
     ORDER BY t.booked_at DESC, t.created_at DESC, t.id
     LIMIT $${params.length - 1} OFFSET $${params.length}`,
    params,
  );
  res.set('X-Total-Count', String(total.rows[0].count));
  res.json(result.rows.map(mapTxn));
});

router.get('/review-count', requireAuth, async (req, res) => {
  const result = await query(
    'SELECT COUNT(*)::int AS count FROM transactions WHERE user_id = $1 AND needs_review = true AND is_transfer = false',
    [req.userId],
  );
  res.json({ count: result.rows[0].count });
});

router.get('/review-groups', requireAuth, async (req, res) => {
  try {
    await runTransferDetection(req.userId);
  } catch (e) {
    console.error('transfer detection failed', e.message);
  }
  const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 50, 1), 200);
  const rows = await query(
    `SELECT id, payee, note, raw_text, direction, amount, booked_at, COALESCE(merchant_key, '') AS merchant_key,
            (SELECT CASE WHEN fa.institution IS NULL OR fa.institution = '' OR position(lower(fa.institution) in lower(fa.name)) > 0 THEN fa.name ELSE fa.institution || ' ' || fa.name END FROM financial_accounts fa WHERE fa.id = transactions.account_id) AS account_name
     FROM transactions
     WHERE user_id = $1 AND (needs_review = true OR category_id IS NULL) AND is_transfer = false
     ORDER BY booked_at DESC, created_at DESC`,
    [req.userId],
  );
  const groups = new Map();
  for (const t of rows.rows) {
    const key = t.merchant_key || merchantKey(t.payee, t.raw_text);
    const gk = `${key}|${t.direction}`;
    let g = groups.get(gk);
    if (!g) {
      g = { merchantKey: key, direction: t.direction, count: 0, totalDebit: 0, totalCredit: 0, sampleRow: t, accounts: new Set(), ids: [] };
      groups.set(gk, g);
    }
    g.count += 1;
    g.ids.push(t.id);
    if (t.account_name) g.accounts.add(t.account_name);
    if (t.direction === 'debit') g.totalDebit += Number(t.amount);
    else g.totalCredit += Number(t.amount);
  }
  const top = [...groups.values()]
    .sort((a, b) => b.count - a.count || b.totalDebit + b.totalCredit - (a.totalDebit + a.totalCredit))
    .slice(0, limit);

  const matched = new Set();
  try {
    const sug = await getTransferSuggestions(req.userId);
    for (const p of sug.pairs) {
      if (p.debit.mine) matched.add(p.debit.id);
      if (p.credit.mine) matched.add(p.credit.id);
    }
  } catch (e) {
    console.error('transfer suggestions failed', e.message);
  }
  const ctx = createCategorizeContext(req.userId, { bulk: true });
  const names = await query('SELECT id, name FROM categories WHERE user_id = $1', [req.userId]);
  const nameById = new Map(names.rows.map((c) => [c.id, c.name]));
  const out = [];
  const nameHints = await loadNameHints(req.userId);
  for (const g of top) {
    const t = g.sampleRow;
    const sug = await resolveCategoryDetailed(
      req.userId,
      { payee: t.payee, note: t.note, rawText: t.raw_text, merchantKey: g.merchantKey },
      g.direction,
      ctx,
    );
    out.push({
      merchantKey: g.merchantKey,
      label: merchantLabel(g.merchantKey, t.payee),
      count: g.count,
      totalDebit: Math.round(g.totalDebit * 100) / 100,
      totalCredit: Math.round(g.totalCredit * 100) / 100,
      direction: g.direction,
      sample: { payee: t.payee, bookedAt: t.booked_at, amount: Number(t.amount), accountName: t.account_name ?? null },
      accountNames: [...g.accounts],
      suggestedCategoryId: sug.categoryId,
      suggestedCategoryName: sug.categoryId ? nameById.get(sug.categoryId) ?? null : null,
      transferHint: (() => {
        const h = matchNameHint({ payee: t.payee, note: t.note }, nameHints);
        if (h) return { name: h.label, kind: h.kind };
        const n = g.ids.filter((id) => matched.has(id)).length;
        return n > 0 ? { name: `${n} of ${g.count} have a same-amount entry in another account`, kind: 'match' } : null;
      })(),
      suggestionSource: sug.categoryId ? (sug.source === 'heuristic' ? 'heuristic' : 'history') : null,
    });
  }
  res.json(out);
});

const reviewApplySchema = z.object({
  merchantKey: z.string().max(200),
  direction: z.enum(['debit', 'credit']),
  categoryId: z.string().uuid(),
  createRule: z.boolean().optional(),
});

router.post('/review-groups/apply', requireAuth, async (req, res) => {
  const parsed = reviewApplySchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { merchantKey: key, direction, categoryId } = parsed.data;
  const createRule = parsed.data.createRule ?? true;
  try {
    await assertCategoryMatchesDirection(req.userId, categoryId, direction);
  } catch (e) {
    return res.status(e.status || 400).json({ error: e.message });
  }
  const result = await query(
    `UPDATE transactions SET category_id = $4, needs_review = false
      WHERE user_id = $1 AND direction = $3 AND category_id IS NULL
        AND COALESCE(NULLIF(merchant_key, ''), '') = $2`,
    [req.userId, key, direction, categoryId],
  );
  if (createRule && isUsableMerchantKey(key)) {
    const label = merchantLabel(key);
    const dup = await query(
      `SELECT 1 FROM category_rules WHERE user_id = $1 AND category_id = $2 AND match_type = 'payee_contains'
         AND lower(match_value) = lower($3)`,
      [req.userId, categoryId, label],
    );
    if (!dup.rows.length) {
      await query(
        `INSERT INTO category_rules (user_id, match_type, match_value, category_id, priority)
         VALUES ($1, 'payee_contains', $2, $3, 10)`,
        [req.userId, label, categoryId],
      );
    }
  }
  res.json({ updated: result.rowCount });
});

const groupTransferSchema = z.object({
  merchantKey: z.string().max(200),
  direction: z.enum(['debit', 'credit']),
});

router.post('/review-groups/mark-transfers', requireAuth, async (req, res) => {
  const parsed = groupTransferSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  res.json(await pairMerchantGroup(req.userId, { ...parsed.data, markAll: true }));
});

router.post('/review-groups/find-matches', requireAuth, async (req, res) => {
  const parsed = groupTransferSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  res.json(await pairMerchantGroup(req.userId, { ...parsed.data, markAll: false }));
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
  if (d.categoryId) {
    try {
      await assertCategoryMatchesDirection(req.userId, d.categoryId, d.direction);
    } catch (e) {
      return res.status(e.status || 400).json({ error: e.message });
    }
  }
  const result = await insertTransaction(req.userId, d);
  if (result.status === 'duplicate') {
    return res.status(409).json({ error: 'Duplicate transaction' });
  }
  const row = await fetchTxn(req.userId, result.id);
  res.status(201).json(row);
});

router.patch('/:id', requireAuth, async (req, res) => {
  const parsed = updateSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  const existing = await query('SELECT * FROM transactions WHERE user_id = $1 AND id = $2', [
    req.userId,
    req.params.id,
  ]);
  if (!existing.rows.length) return res.status(404).json({ error: 'Not found' });
  const cur = existing.rows[0];

  const bookedAt = d.bookedAt ?? String(cur.booked_at).slice(0, 10);
  const amount = d.amount ?? Number(cur.amount);
  const direction = d.direction ?? cur.direction;
  const payee = d.payee !== undefined ? d.payee?.trim() || null : cur.payee;
  const note = d.note !== undefined ? d.note?.trim() || null : cur.note;
  let categoryId = d.categoryId !== undefined ? d.categoryId : cur.category_id;
  if (d.categoryId === undefined && (d.payee || d.note)) {
    categoryId = await resolveCategory(req.userId, { payee, note, rawText: cur.raw_text }, direction);
  }
  if (categoryId) {
    try {
      await assertCategoryMatchesDirection(req.userId, categoryId, direction);
    } catch (e) {
      return res.status(e.status || 400).json({ error: e.message });
    }
  }
  const needsReview = !categoryId;
  const key = merchantKey(payee, cur.raw_text);

  await query(
    `UPDATE transactions SET
       account_id = COALESCE($3, account_id),
       category_id = $4,
       booked_at = COALESCE($5, booked_at),
       amount = COALESCE($6, amount),
       direction = COALESCE($7, direction),
       payee = $8,
       note = $9,
       needs_review = $10,
       merchant_key = $11
     WHERE user_id = $1 AND id = $2`,
    [
      req.userId,
      req.params.id,
      d.accountId ?? null,
      categoryId,
      d.bookedAt ?? null,
      d.amount ?? null,
      d.direction ?? null,
      payee,
      note,
      needsReview,
      key,
    ],
  );
  res.json(await fetchTxn(req.userId, req.params.id));
});

router.delete('/:id', requireAuth, async (req, res) => {
  const result = await query('DELETE FROM transactions WHERE user_id = $1 AND id = $2 RETURNING id', [
    req.userId,
    req.params.id,
  ]);
  if (!result.rows.length) return res.status(404).json({ error: 'Not found' });
  res.json({ ok: true });
});

const categoryPatchSchema = z.object({
  categoryId: z.string().uuid().nullable(),
  createRule: z.boolean().optional(),
  matchValue: z.string().max(200).optional(),
  applyToSimilar: z.boolean().optional(),
});

router.patch('/:id/category', requireAuth, async (req, res) => {
  const parsed = categoryPatchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { categoryId, createRule, matchValue } = parsed.data;
  const applyToSimilar = parsed.data.applyToSimilar ?? Boolean(categoryId);

  const existing = await query(
    'SELECT payee, direction, raw_text, merchant_key FROM transactions WHERE user_id = $1 AND id = $2',
    [req.userId, req.params.id],
  );
  if (!existing.rows.length) return res.status(404).json({ error: 'Not found' });
  const cur = existing.rows[0];
  if (categoryId) {
    try {
      await assertCategoryMatchesDirection(req.userId, categoryId, cur.direction);
    } catch (e) {
      return res.status(e.status || 400).json({ error: e.message });
    }
  }
  const key = cur.merchant_key ?? merchantKey(cur.payee, cur.raw_text);

  await query(
    `UPDATE transactions SET category_id = $3, needs_review = $4, merchant_key = $5
     WHERE user_id = $1 AND id = $2`,
    [req.userId, req.params.id, categoryId, !categoryId, key],
  );

  let similarUpdated = 0;
  if (categoryId && applyToSimilar && isUsableMerchantKey(key)) {
    const r = await query(
      `UPDATE transactions SET category_id = $3, needs_review = false
        WHERE user_id = $1 AND merchant_key = $2 AND direction = $4
          AND category_id IS NULL AND id <> $5`,
      [req.userId, key, categoryId, cur.direction, req.params.id],
    );
    similarUpdated = r.rowCount;
  }

  if (createRule && categoryId) {
    const needle = (matchValue || cur.payee || '').trim();
    if (needle.length >= 2) {
      await query(
        `INSERT INTO category_rules (user_id, match_type, match_value, category_id, priority)
         VALUES ($1, 'payee_contains', $2, $3, 10)`,
        [req.userId, needle, categoryId],
      );
    }
  }

  res.json({ ...(await fetchTxn(req.userId, req.params.id)), similarUpdated });
});

const personalPatchSchema = z.object({
  isPersonal: z.boolean(),
  applyToMerchant: z.boolean().optional(),
});

router.patch('/:id/personal', requireAuth, async (req, res) => {
  const parsed = personalPatchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { isPersonal, applyToMerchant } = parsed.data;
  const existing = await query(
    'SELECT payee, raw_text, merchant_key FROM transactions WHERE user_id = $1 AND id = $2',
    [req.userId, req.params.id],
  );
  if (!existing.rows.length) return res.status(404).json({ error: 'Not found' });
  const cur = existing.rows[0];
  const key = cur.merchant_key ?? merchantKey(cur.payee, cur.raw_text);
  await query('UPDATE transactions SET is_personal = $3 WHERE user_id = $1 AND id = $2', [
    req.userId, req.params.id, isPersonal,
  ]);
  let merchantUpdated = 0;
  if (applyToMerchant && isUsableMerchantKey(key)) {
    if (isPersonal) {
      await query(
        'INSERT INTO personal_merchants (user_id, merchant_key) VALUES ($1, $2) ON CONFLICT DO NOTHING',
        [req.userId, key],
      );
    } else {
      await query('DELETE FROM personal_merchants WHERE user_id = $1 AND merchant_key = $2', [req.userId, key]);
    }
    const r = await query(
      `UPDATE transactions SET is_personal = $3
        WHERE user_id = $1 AND merchant_key = $2 AND id <> $4 AND is_personal <> $3`,
      [req.userId, key, isPersonal, req.params.id],
    );
    merchantUpdated = r.rowCount;
  }
  res.json({ ...(await fetchTxn(req.userId, req.params.id)), merchantUpdated });
});

async function fetchTxn(userId, id) {
  const result = await query(
    `SELECT t.id, t.user_id, t.account_id, t.category_id, t.booked_at, t.amount, t.direction,
            t.payee, t.note, t.source, t.needs_review, t.created_at,
            t.is_transfer, t.transfer_pair_id, t.transfer_source, t.is_personal,
            c.name AS category_name, c.icon AS category_icon,
            a.name AS account_name,
            tp.account_name AS partner_account, tp.booked_at AS partner_booked_at, tp.owner_name AS partner_owner, tp.user_id AS partner_user_id
     FROM transactions t
     LEFT JOIN categories c ON c.id = t.category_id
     JOIN financial_accounts a ON a.id = t.account_id
     ${partnerJoin('$3')}
     WHERE t.user_id = $1 AND t.id = $2`,
    [userId, id, await householdIdOf(userId)],
  );
  return mapTxn(result.rows[0]);
}

function mapTxn(row) {
  const needsReview = row.needs_review;
  return {
    id: row.id,
    userId: row.user_id,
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
    isPersonal: row.is_personal === true,
    needsReview,
    reviewReason: needsReview
      ? 'Imported without a budget category — pick one so spend charts and budgets stay accurate.'
      : null,
    createdAt: row.created_at,
    isTransfer: row.is_transfer ?? false,
    transferPairId: row.transfer_pair_id ?? null,
    transferSource: row.transfer_source ?? null,
    transferPartner: row.partner_account
      ? {
          accountName: row.partner_account,
          bookedAt: row.partner_booked_at,
          ownerName: row.partner_user_id === row.user_id ? null : row.partner_owner,
        }
      : null,
  };
}

export default router;

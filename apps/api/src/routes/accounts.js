import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { HouseholdError, resolveShareUpdate } from '../services/householdCore.js';
import { getMembership } from '../services/householdService.js';

const router = Router();

const accountKinds = [
  'savings', 'current', 'credit', 'upi', 'cash',
  'mf', 'demat', 'fd', 'loan', 'other',
];
const purposes = ['expense', 'investment', 'liability'];

const createSchema = z.object({
  name: z.string().min(1).max(120),
  kind: z.enum(accountKinds),
  purpose: z.enum(purposes).default('expense'),
  institution: z.string().max(120).optional(),
  shareWithHousehold: z.boolean().optional(),
  householdId: z.string().uuid().optional().nullable(),
});

router.get('/', requireAuth, async (req, res) => {
  const result = await query(
    `SELECT id, name, kind, purpose, institution, currency,
            share_with_household, household_id, created_at
     FROM financial_accounts WHERE user_id = $1
     ORDER BY purpose, name`,
    [req.userId],
  );
  res.json(result.rows.map(mapAccount));
});

router.post('/', requireAuth, async (req, res) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  let share;
  try {
    share = resolveShareUpdate(d, await getMembership(req.userId));
  } catch (err) {
    if (err instanceof HouseholdError) return res.status(err.status).json({ error: err.message });
    throw err;
  }
  const result = await query(
    `INSERT INTO financial_accounts
       (user_id, name, kind, purpose, institution, share_with_household, household_id)
     VALUES ($1, $2, $3, $4, $5, $6, $7)
     RETURNING id, name, kind, purpose, institution, currency,
               share_with_household, household_id, created_at`,
    [
      req.userId,
      d.name.trim(),
      d.kind,
      d.purpose,
      d.institution?.trim() || null,
      share?.share ?? false,
      share?.householdId ?? null,
    ],
  );
  res.status(201).json(mapAccount(result.rows[0]));
});

router.patch('/:id', requireAuth, async (req, res) => {
  const parsed = createSchema.partial().safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const d = parsed.data;
  let share;
  try {
    share = resolveShareUpdate(d, await getMembership(req.userId));
  } catch (err) {
    if (err instanceof HouseholdError) return res.status(err.status).json({ error: err.message });
    throw err;
  }
  const fields = [];
  const values = [req.userId, req.params.id];
  let i = 3;
  if (d.name !== undefined) { fields.push(`name = $${i++}`); values.push(d.name.trim()); }
  if (d.kind !== undefined) { fields.push(`kind = $${i++}`); values.push(d.kind); }
  if (d.purpose !== undefined) { fields.push(`purpose = $${i++}`); values.push(d.purpose); }
  if (d.institution !== undefined) { fields.push(`institution = $${i++}`); values.push(d.institution?.trim() || null); }
  if (share) {
    fields.push(`share_with_household = $${i++}`); values.push(share.share);
    fields.push(`household_id = $${i++}`); values.push(share.householdId);
  }
  if (!fields.length) return res.status(400).json({ error: 'No fields to update' });
  const result = await query(
    `UPDATE financial_accounts SET ${fields.join(', ')}
     WHERE user_id = $1 AND id = $2
     RETURNING id, name, kind, purpose, institution, currency,
               share_with_household, household_id, created_at`,
    values,
  );
  if (!result.rows.length) return res.status(404).json({ error: 'Account not found' });
  res.json(mapAccount(result.rows[0]));
});

function mapAccount(row) {
  return {
    id: row.id,
    name: row.name,
    kind: row.kind,
    purpose: row.purpose,
    institution: row.institution,
    currency: row.currency,
    shareWithHousehold: row.share_with_household,
    householdId: row.household_id,
    createdAt: row.created_at,
  };
}

export default router;

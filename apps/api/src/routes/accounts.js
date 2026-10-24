import { Router } from 'express';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { HouseholdError, resolveShareUpdate, sharedAccountsSql } from '../services/householdCore.js';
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
  defaultPersonal: z.boolean().optional(),
});

router.get('/', requireAuth, async (req, res) => {
  const result = await query(
    `SELECT id, name, kind, purpose, institution, currency,
            share_with_household, household_id, joint_group_id, default_personal, created_at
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
               share_with_household, household_id, joint_group_id, default_personal, created_at`,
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
  if (d.defaultPersonal !== undefined) { fields.push(`default_personal = $${i++}`); values.push(d.defaultPersonal); }
  if (share) {
    fields.push(`share_with_household = $${i++}`); values.push(share.share);
    fields.push(`household_id = $${i++}`); values.push(share.householdId);
  }
  if (!fields.length) return res.status(400).json({ error: 'No fields to update' });
  const result = await query(
    `UPDATE financial_accounts SET ${fields.join(', ')}
     WHERE user_id = $1 AND id = $2
     RETURNING id, name, kind, purpose, institution, currency,
               share_with_household, household_id, joint_group_id, default_personal, created_at`,
    values,
  );
  if (!result.rows.length) return res.status(404).json({ error: 'Account not found' });
  res.json(mapAccount(result.rows[0]));
});

router.get('/joint-candidates', requireAuth, async (req, res) => {
  const membership = await getMembership(req.userId);
  if (!membership) return res.json([]);
  const r = await query(
    `SELECT a.id, a.name, a.institution, a.joint_group_id, u.display_name
     FROM financial_accounts a JOIN users u ON u.id = a.user_id
     WHERE a.id IN (${sharedAccountsSql('$1')}) AND a.user_id <> $2 AND a.purpose = 'expense'
     ORDER BY u.display_name, a.name`,
    [membership.householdId, req.userId],
  );
  res.json(r.rows.map((x) => ({
    id: x.id, name: x.name, institution: x.institution,
    jointGroupId: x.joint_group_id, memberName: x.display_name,
  })));
});

const linkSchema = z.object({ withAccountId: z.string().uuid() });

router.post('/:id/link-joint', requireAuth, async (req, res) => {
  const parsed = linkSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const membership = await getMembership(req.userId);
  if (!membership) return res.status(409).json({ error: 'Join a household before linking a joint account.' });
  const other = parsed.data.withAccountId;
  if (other === req.params.id) return res.status(400).json({ error: 'Pick a different account.' });
  const rows = await query(
    `SELECT a.id, a.user_id, a.joint_group_id FROM financial_accounts a
     WHERE a.id = ANY($2::uuid[]) AND a.id IN (${sharedAccountsSql('$1')})`,
    [membership.householdId, [req.params.id, other]],
  );
  const mine = rows.rows.find((r) => r.id === req.params.id);
  const partner = rows.rows.find((r) => r.id === other);
  if (!mine || mine.user_id !== req.userId) {
    return res.status(409).json({ error: 'Share your account with the household before linking it as joint.' });
  }
  if (!partner || partner.user_id === req.userId) {
    return res.status(409).json({ error: "Choose a household member's shared account to link with." });
  }
  const group = partner.joint_group_id ?? mine.joint_group_id ?? randomUUID();
  const ids = [mine.id, partner.id];
  const oldGroups = [mine.joint_group_id, partner.joint_group_id].filter((g) => g && g !== group);
  await query(
    `UPDATE financial_accounts SET joint_group_id = $1
     WHERE id = ANY($2::uuid[]) OR joint_group_id = ANY($3::uuid[])`,
    [group, ids, oldGroups],
  );
  res.json({ jointGroupId: group });
});

router.delete('/:id/link-joint', requireAuth, async (req, res) => {
  const r = await query(
    `UPDATE financial_accounts SET joint_group_id = NULL WHERE user_id = $1 AND id = $2 RETURNING id`,
    [req.userId, req.params.id],
  );
  if (!r.rows.length) return res.status(404).json({ error: 'Account not found' });
  await query(
    `UPDATE financial_accounts SET joint_group_id = NULL
     WHERE joint_group_id IS NOT NULL AND joint_group_id IN (
       SELECT joint_group_id FROM financial_accounts WHERE joint_group_id IS NOT NULL
       GROUP BY joint_group_id HAVING COUNT(*) < 2)`,
  );
  res.status(204).end();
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
    jointGroupId: row.joint_group_id ?? null,
    defaultPersonal: row.default_personal === true,
    createdAt: row.created_at,
  };
}

export default router;

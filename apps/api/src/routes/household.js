import { Router } from 'express';
import { z } from 'zod';
import { requireAuth } from '../middleware/auth.js';
import { resolvePeriod } from '../services/period.js';
import { HouseholdError } from '../services/householdCore.js';
import {
  createHousehold,
  createInvite,
  deleteHousehold,
  getHouseholdOverview,
  joinHousehold,
  leaveHousehold,
  listInvites,
  removeMember,
  requireMembership,
  requireOwner,
  revokeInvite,
  transferOwnership,
} from '../services/householdService.js';
import {
  deleteHouseholdBudget,
  householdBudgets,
  householdNetWorth,
  householdSummary,
  householdTransactions,
  setHouseholdBudget,
} from '../services/householdViews.js';

const router = Router();

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MONTH = /^\d{4}-\d{2}$/;

/** Wraps async handlers: HouseholdError -> its HTTP status, everything else -> Express error handler. */
const h = (fn) => async (req, res, next) => {
  try {
    await fn(req, res);
  } catch (err) {
    if (err instanceof HouseholdError) return res.status(err.status).json({ error: err.message });
    next(err);
  }
};

const parse = (schema, body) => {
  const r = schema.safeParse(body);
  if (!r.success) throw new HouseholdError(400, r.error.issues[0]?.message ?? 'Invalid request');
  return r.data;
};

const uuidParam = (value) => {
  if (!UUID.test(String(value))) throw new HouseholdError(400, 'Invalid id');
  return String(value);
};

/* ---------- membership ---------- */

router.get('/', requireAuth, h(async (req, res) => {
  res.json({ household: await getHouseholdOverview(req.userId) });
}));

router.post('/', requireAuth, h(async (req, res) => {
  const { name } = parse(z.object({ name: z.string().trim().min(1, 'Give the household a name').max(80) }), req.body);
  await createHousehold(req.userId, name);
  res.status(201).json({ household: await getHouseholdOverview(req.userId) });
}));

router.delete('/', requireAuth, h(async (req, res) => {
  await deleteHousehold(req.userId);
  res.json({ ok: true });
}));

router.post('/join', requireAuth, h(async (req, res) => {
  const { code } = parse(z.object({ code: z.string().min(1, 'Enter the invite code').max(40) }), req.body);
  await joinHousehold(req.userId, code);
  res.json({ household: await getHouseholdOverview(req.userId) });
}));

router.post('/leave', requireAuth, h(async (req, res) => {
  await leaveHousehold(req.userId);
  res.json({ ok: true });
}));

router.delete('/members/:userId', requireAuth, h(async (req, res) => {
  await removeMember(req.userId, uuidParam(req.params.userId));
  res.json({ ok: true });
}));

router.post('/owner', requireAuth, h(async (req, res) => {
  const { userId } = parse(z.object({ userId: z.string().uuid() }), req.body);
  await transferOwnership(req.userId, userId);
  res.json({ household: await getHouseholdOverview(req.userId) });
}));

/* ---------- invites (owner only) ---------- */

router.get('/invites', requireAuth, h(async (req, res) => {
  res.json(await listInvites(req.userId));
}));

router.post('/invites', requireAuth, h(async (req, res) => {
  const { inviteeEmail } = parse(
    z.object({ inviteeEmail: z.string().trim().email().max(320).optional().or(z.literal('')) }),
    req.body ?? {},
  );
  res.status(201).json(await createInvite(req.userId, inviteeEmail));
}));

router.delete('/invites/:id', requireAuth, h(async (req, res) => {
  await revokeInvite(req.userId, uuidParam(req.params.id));
  res.json({ ok: true });
}));

/* ---------- merged read-only views (shared accounts only) ---------- */

router.get('/summary', requireAuth, h(async (req, res) => {
  const m = await requireMembership(req.userId);
  const period = resolvePeriod(req.query, { defaultKind: 'month' });
  res.json(await householdSummary(m.householdId, period));
}));

router.get('/transactions', requireAuth, h(async (req, res) => {
  const m = await requireMembership(req.userId);
  const period = resolvePeriod(req.query, { defaultKind: null });
  const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 50, 1), 500);
  const offset = Math.max(parseInt(req.query.offset, 10) || 0, 0);
  const memberId = req.query.memberId ? uuidParam(req.query.memberId) : null;
  const { total, items } = await householdTransactions(m.householdId, period, {
    limit,
    offset,
    memberId,
    categoryName: req.query.categoryName ? String(req.query.categoryName).slice(0, 80) : null,
    categorySlug: req.query.categorySlug ? String(req.query.categorySlug).slice(0, 80) : null,
  });
  res.set('X-Total-Count', String(total));
  res.json(items);
}));

router.get('/net-worth', requireAuth, h(async (req, res) => {
  const m = await requireMembership(req.userId);
  res.json(await householdNetWorth(m.householdId));
}));

/* ---------- household budgets: any member reads, OWNER ONLY writes ---------- */

const monthParam = (value) => {
  if (!MONTH.test(String(value ?? ''))) throw new HouseholdError(400, 'Query month=YYYY-MM required');
  return String(value);
};

router.get('/budgets', requireAuth, h(async (req, res) => {
  const m = await requireMembership(req.userId);
  res.json(await householdBudgets(m.householdId, monthParam(req.query.month)));
}));

router.put('/budgets', requireAuth, h(async (req, res) => {
  const m = await requireOwner(req.userId);
  const body = parse(
    z.object({
      categorySlug: z.string().min(1).max(80),
      month: z.string().regex(MONTH, 'month must be YYYY-MM'),
      limitAmount: z.number().positive('The limit must be more than zero'),
    }),
    req.body,
  );
  await setHouseholdBudget(m.householdId, body);
  res.json({ ok: true });
}));

router.delete('/budgets', requireAuth, h(async (req, res) => {
  const m = await requireOwner(req.userId);
  const slug = String(req.query.categorySlug ?? '');
  if (!slug) throw new HouseholdError(400, 'Query categorySlug required');
  await deleteHouseholdBudget(m.householdId, slug, monthParam(req.query.month));
  res.json({ ok: true });
}));

export default router;
